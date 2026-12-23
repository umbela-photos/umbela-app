import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../providers.dart';
import '../storage/secure_storage.dart';
import '../storage/encrypted_cache.dart';
import 'pairing.dart';
import 'profile.dart';

class SecurityState {
  const SecurityState({
    this.profiles = const [],
    this.activeId,
    this.biometric = true,
    this.defaultBridges = const [],
  });

  final List<Profile> profiles;

  /// The profile being used (or about to be unlocked): the last one used.
  final String? activeId;

  /// ON: KEKs behind biometrics, asked once per session, app locks in
  /// background. OFF: KEKs stored without biometrics, never locks.
  final bool biometric;

  /// Bridges for every profile that has none of its own, and for a server
  /// that is still being paired.
  final List<String> defaultBridges;

  /// What Tor should use for [profile] (null: a profile not saved yet).
  List<String> bridgesFor(Profile? profile) =>
      profile != null && profile.bridges.isNotEmpty
      ? profile.bridges
      : defaultBridges;

  Profile? get active {
    for (final p in profiles) {
      if (p.id == activeId) return p;
    }
    return null;
  }

  bool hasServer(PairingData server) => profiles.any(
    (p) => p.pairing.onion == server.onion && p.pairing.port == server.port,
  );

  PairingData? get pairing => active?.pairing;
  bool get kekStored => active?.kekStored ?? false;

  SecurityState copyWith({
    List<Profile>? profiles,
    String? activeId,
    bool clearActive = false,
    bool? biometric,
    List<String>? defaultBridges,
  }) => SecurityState(
    profiles: profiles ?? this.profiles,
    activeId: clearActive ? null : activeId ?? this.activeId,
    biometric: biometric ?? this.biometric,
    defaultBridges: defaultBridges ?? this.defaultBridges,
  );
}

class SecurityController extends AsyncNotifier<SecurityState> {
  /// Every profile's KEK, in RAM from the first read until the app locks:
  /// that is what makes one biometric prompt enough for the whole session.
  Map<String, Uint8List>? _keks;

  @override
  Future<SecurityState> build() async {
    final store = ref.read(secureStoreProvider);
    final profiles = await store.readProfiles();
    final saved = await store.readActiveId();
    final active = profiles.any((p) => p.id == saved)
        ? saved
        : profiles.isEmpty
        ? null
        : profiles.first.id;
    ref.onDispose(wipeKeks);
    return SecurityState(
      profiles: profiles,
      activeId: active,
      biometric: await store.readBiometric(),
      defaultBridges: await store.readDefaultBridges(),
    );
  }

  SecurityState get _s => state.value ?? const SecurityState();
  SecureStore get _store => ref.read(secureStoreProvider);

  Future<void> _save(SecurityState next) async {
    await _store.saveProfiles(next.profiles);
    await _store.saveActiveId(next.activeId);
    state = AsyncData(next);
  }

  /// Adds a paired server as a profile (named after its user) and makes it the active one.
  Future<Profile> addProfile({
    required String name,
    required ProfileColor color,
    required PairingData pairing,
  }) async {
    final profile = Profile(
      id: Profile.newId(),
      name: name.trim(),
      color: color,
      // Without the authorization key: that one only goes to the vault.
      pairing: PairingData.fromJson(pairing.toJson()),
    );
    await _save(
      _s.copyWith(profiles: [..._s.profiles, profile], activeId: profile.id),
    );
    return profile;
  }

  Future<void> setActive(String id) async {
    if (id == _s.activeId || !_s.profiles.any((p) => p.id == id)) return;
    await _save(_s.copyWith(activeId: id));
  }

  /// Saves [profileId]'s bridges. With [makeDefault] the same list also
  /// becomes the default for profiles that have none.
  Future<void> setBridges(
    String profileId,
    List<String> lines, {
    bool makeDefault = false,
  }) async {
    if (makeDefault) await _store.saveDefaultBridges(lines);
    await _save(
      _s.copyWith(
        profiles: [
          for (final p in _s.profiles)
            p.id == profileId ? p.copyWith(bridges: lines) : p,
        ],
        defaultBridges: makeDefault ? lines : null,
      ),
    );
  }

  // --- KEKs -------------------------------------------------------------

  Future<Map<String, Uint8List>>? _loading;

  /// Reads the vault once per session (this is the biometric prompt).
  Future<Map<String, Uint8List>> _loaded() {
    final cached = _keks;
    if (cached != null) return Future.value(cached);
    return _loading ??= _read().whenComplete(() => _loading = null);
  }

  Future<Map<String, Uint8List>> _read() async {
    // Nothing saved yet: nothing to read, so no biometric prompt either.
    if (!_s.profiles.any(_inVault)) return _keks = {};
    final read =
        await ref.read(kekVaultProvider).read(biometric: _s.biometric) ?? {};
    // A KEK saved by the single-server app belongs to the migrated profile.
    final legacy = read.remove(legacyKekId);
    if (legacy != null && _s.profiles.isNotEmpty) {
      read[_s.profiles.first.id] = legacy;
    }
    return _keks = read;
  }

  Future<void> _flush() async {
    final vault = ref.read(kekVaultProvider);
    final keks = _keks ?? {};
    if (keks.isEmpty) return vault.delete();
    await vault.write(keks, biometric: _s.biometric);
  }

  static bool _inVault(Profile p) => p.kekStored || p.authStored;

  Future<void> _setStored(String id, bool stored, {bool? auth}) async {
    final profiles = [
      for (final p in _s.profiles)
        p.id == id ? p.copyWith(kekStored: stored, authStored: auth) : p,
    ];
    await _save(_s.copyWith(profiles: profiles));
  }

  Future<void> storeKek(
    String id,
    Uint8List kek, {
    required bool biometric,
    Uint8List? clientAuth,
  }) async {
    // Switching mode re-saves every profile's KEK in the new storage.
    final keks = await _loaded();
    keks[id] = Uint8List.fromList(kek);
    if (clientAuth != null) {
      keks[_authId(id)] = Uint8List.fromList(clientAuth);
    }
    await _store.saveBiometric(biometric);
    state = AsyncData(_s.copyWith(biometric: biometric));
    await _flush();
    await _setStored(id, true, auth: clientAuth == null ? null : true);
  }

  /// A copy of [id]'s KEK, or null if none is stored. The first call of a
  /// session may show the biometric prompt; later ones are silent.
  Future<Uint8List?> readKek(String id) async {
    final kek = (await _loaded())[id];
    return kek == null ? null : Uint8List.fromList(kek);
  }

  /// A copy of [id]'s onion authorization key, kept like its KEK.
  Future<Uint8List?> readClientAuth(String id) => readKek(_authId(id));

  static String _authId(String id) => 'auth:$id';

  static String _cacheId(String id) => 'cache:$id';

  /// The key of [id]'s encrypted cache, made the first time. It lives with the
  /// KEKs, so it has the same protection: null while the app is locked with
  /// biometrics, and each biometric prompt opens it too.
  Future<Uint8List?> cacheKey(String id) async {
    if (_keks == null && _s.biometric) return null;
    return _randomKey(_cacheId(id));
  }

  static String _libraryId(String id) => 'lib:$id';

  /// The key of [id]'s local library, made and kept like the cache's.
  Future<Uint8List> libraryKey(String id) => _randomKey(_libraryId(id));

  static Future<Directory> _libraryDir(String id) async =>
      Directory('${(await getApplicationSupportDirectory()).path}/library/$id');

  Future<File> libraryFile(String id) async =>
      File('${(await _libraryDir(id)).path}/library.db');

  Future<void> _deleteLibrary(String id) async {
    try {
      final dir = await _libraryDir(id);
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  Future<Uint8List> _randomKey(String name) async {
    final keks = await _loaded();
    var key = keks[name];
    if (key == null) {
      final random = Random.secure();
      key = keks[name] = Uint8List.fromList(
        List.generate(32, (_) => random.nextInt(256)),
      );
      await _flush();
    }
    return Uint8List.fromList(key);
  }

  /// Destroys [id]'s cache and library, and their keys: what they held can
  /// never be read again.
  Future<void> eraseCache(String id) async {
    await AppCache.delete(id);
    await _deleteLibrary(id);
    final keks = _keks;
    if (keks == null) return;
    keks.remove(_cacheId(id))?.fillRange(0, 32, 0);
    keks.remove(_libraryId(id))?.fillRange(0, 32, 0);
    await _flush();
  }

  /// Moves every stored KEK between biometric and plain storage.
  Future<void> setBiometric(bool value) async {
    if (value == _s.biometric) return;
    if (_s.profiles.any(_inVault)) {
      await _loaded();
      state = AsyncData(_s.copyWith(biometric: value));
      await _flush();
    }
    await _store.saveBiometric(value);
    state = AsyncData(_s.copyWith(biometric: value));
  }

  /// The stored KEK no longer opens the server (e.g. password changed).
  Future<void> forgetKek(String id) async {
    final keks = await _loaded();
    keks.remove(id)?.fillRange(0, 32, 0);
    await _flush();
    await _setStored(id, false);
  }

  /// Drops the in-memory KEKs (the app locked); the next unlock reads the
  /// vault, and so asks for biometrics, again.
  void wipeKeks() {
    final keks = _keks;
    if (keks == null) return;
    for (final k in keks.values) {
      k.fillRange(0, k.length, 0);
    }
    _keks = null;
  }

  /// Removes a profile from the phone: its KEK, its cache, its Tor key,
  /// its row.
  Future<void> removeProfile(String id) async {
    final profile = _s.profiles.where((p) => p.id == id).firstOrNull;
    if (profile == null) return;
    if (_inVault(profile)) {
      final keks = await _loaded();
      keks.remove(id)?.fillRange(0, 32, 0);
      keks.remove(_authId(id))?.fillRange(0, 32, 0);
      keks.remove(_cacheId(id))?.fillRange(0, 32, 0);
      keks.remove(_libraryId(id))?.fillRange(0, 32, 0);
      await _flush();
    }
    unawaited(AppCache.delete(id));
    unawaited(_deleteLibrary(id));
    final left = _s.profiles.where((p) => p.id != id).toList();
    // Another profile may be paired with the same server.
    final onion = profile.pairing.onion;
    if (!left.any((p) => p.pairing.onion == onion)) {
      await ref.read(torProxyProvider).forgetOnion(onion);
    }
    final active = _s.activeId == id
        ? (left.isEmpty ? null : left.first.id)
        : _s.activeId;
    await _save(
      _s.copyWith(
        profiles: left,
        activeId: active,
        clearActive: active == null,
      ),
    );
  }
}

final securityProvider =
    AsyncNotifierProvider<SecurityController, SecurityState>(
      SecurityController.new,
    );
