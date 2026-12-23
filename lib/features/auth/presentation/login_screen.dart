import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_icons.dart';
import '../../../app/theme/app_theme.dart';
import '../../../core/providers.dart';
import '../../../core/security/pairing.dart';
import '../../../core/security/profile.dart';
import '../../../core/security/security_controller.dart';
import '../../../core/widgets/common.dart';
import '../controllers/login_controller.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  bool? _biometric; // null until the user touches the switch
  ProfileColor? _color; // null until the user picks one: first free colour

  @override
  void initState() {
    super.initState();
    _user.addListener(() => setState(() {}));
    _pass.addListener(() => setState(() {}));
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoUnlock());
  }

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  /// Returning user: the KEK is already on the phone, so skip the password.
  Future<void> _autoUnlock() async {
    final s = await ref.read(securityProvider.future);
    if (!mounted || s.active == null || !s.kekStored) return;
    // The user asked to switch profile: wait for their pick.
    if (ref.read(holdUnlockProvider)) return;
    await ref.read(loginControllerProvider.notifier).unlockStored();
  }

  Future<void> _select(Profile p) async {
    if (ref.read(loginControllerProvider).isLoading) return;
    ref.invalidate(loginControllerProvider);
    ref.read(holdUnlockProvider.notifier).set(false);
    ref.read(pendingPairingProvider.notifier).set(null);
    _user.clear();
    _pass.clear();
    await ref.read(securityProvider.notifier).setActive(p.id);
    if (p.kekStored && mounted) {
      await ref.read(loginControllerProvider.notifier).unlockStored();
    }
  }

  void _submit(bool biometric, PairingData? pending, ProfileColor color) => ref
      .read(loginControllerProvider.notifier)
      .login(
        _user.text,
        _pass.text,
        biometric: biometric,
        pairing: pending,
        color: color,
      );

  /// Opens the scanner; a valid QR leaves the pairing pending until the login works.
  Future<void> _pairFromQr() async {
    ref.invalidate(loginControllerProvider);
    if (useMock) {
      // No camera in the demo: pair with a made-up server.
      ref.read(pendingPairingProvider.notifier).set(demoPairing());
    } else {
      await context.push('/scan');
    }
    _afterPairing();
  }

  /// Same as the QR, but the user pastes the `umbela://pair` URI.
  Future<void> _pairFromUri() async {
    ref.invalidate(loginControllerProvider);
    final controller = TextEditingController();
    String? error;
    final pairing = await showDialog<PairingData>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.r28),
          ),
          title: const Text('Paste the URI'),
          content: TextField(
            key: const ValueKey('pair-uri'),
            controller: controller,
            autofocus: true,
            maxLines: 3,
            minLines: 1,
            decoration: InputDecoration(
              hintText: 'umbela://pair?...',
              errorText: error,
              errorMaxLines: 3,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                try {
                  final pairing = PairingData.parse(controller.text);
                  final security = ref.read(securityProvider).value;
                  if (security?.hasServer(pairing) ?? false) {
                    setDialog(() => error = 'already a profile');
                    return;
                  }
                  Navigator.pop(ctx, pairing);
                } on PairingFormatException catch (e) {
                  setDialog(() => error = e.message);
                }
              },
              child: const Text('Continue'),
            ),
          ],
        ),
      ),
    );
    if (pairing == null) return;
    ref.read(pendingPairingProvider.notifier).set(pairing);
    _afterPairing();
  }

  void _afterPairing() {
    if (!mounted || ref.read(pendingPairingProvider) == null) return;
    _user.clear();
    _pass.clear();
    setState(() => _color = null);
  }

  @override
  Widget build(BuildContext context) {
    final login = ref.watch(loginControllerProvider);
    final security = ref.watch(securityProvider).value ?? const SecurityState();
    final biometric = _biometric ?? security.biometric;
    final pending = ref.watch(pendingPairingProvider);
    final color = _color ?? Profile.nextColor(security.profiles);
    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -0.5),
            radius: 1.1,
            colors: [AppColors.loginTop, AppColors.deep, AppColors.loginBottom],
            stops: [0, 0.55, 1],
          ),
        ),
        child: Column(
          children: [
            Expanded(child: _Brand(connecting: login.isLoading)),
            _Sheet(
              user: _user,
              pass: _pass,
              hasPassword:
                  _user.text.trim().isNotEmpty && _pass.text.isNotEmpty,
              isNew: pending != null,
              pairing: pending ?? security.pairing,
              canUnlockStored: pending == null && security.kekStored,
              profiles: security.profiles,
              activeId: security.activeId,
              color: color,
              onColor: (c) => setState(() => _color = c),
              onSelect: _select,
              onAdd: _pairFromQr,
              biometric: biometric,
              onBiometric: (v) => setState(() => _biometric = v),
              loading: login.isLoading,
              error: login.hasError ? login.error.toString() : null,
              onSubmit: () => _submit(biometric, pending, color),
              onUnlockStored: () =>
                  ref.read(loginControllerProvider.notifier).unlockStored(),
              onQr: _pairFromQr,
              onUri: _pairFromUri,
            ),
          ],
        ),
      ),
    );
  }
}

PairingData demoPairing() => PairingData(
  onion: 'demo.onion',
  port: 80,
  salt: Uint8List.fromList(List.generate(16, (i) => i + 1)),
  identitySecret: Uint8List(32),
);

class _Brand extends StatefulWidget {
  const _Brand({required this.connecting});

  /// Waiting for Tor: the logo breathes and a ring spins around it.
  final bool connecting;

  @override
  State<_Brand> createState() => _BrandState();
}

class _BrandState extends State<_Brand> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void initState() {
    super.initState();
    if (widget.connecting) _ctrl.repeat();
  }

  @override
  void didUpdateWidget(_Brand old) {
    super.didUpdateWidget(old);
    if (widget.connecting && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!widget.connecting && _ctrl.isAnimating) {
      _ctrl.animateTo(1).whenComplete(() => _ctrl.value = 0);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Center(
        child: SingleChildScrollView(
          // The logo's glow reaches far past its box: clipping it shows a
          // square when the keyboard shrinks this area.
          clipBehavior: Clip.none,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedBuilder(
                animation: _ctrl,
                builder: (context, child) {
                  final t = _ctrl.value;
                  final pulse = widget.connecting
                      ? (math.sin(t * 2 * math.pi) + 1) / 2
                      : 0.0;
                  return SizedBox(
                    width: 148,
                    height: 148,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        if (widget.connecting)
                          Transform.rotate(
                            angle: t * 2 * math.pi,
                            child: SizedBox(
                              width: 148,
                              height: 148,
                              child: CustomPaint(painter: _RingPainter()),
                            ),
                          ),
                        Transform.scale(
                          scale: 1 + 0.05 * pulse,
                          child: Container(
                            width: 124,
                            height: 124,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white, width: 4),
                              boxShadow: [
                                BoxShadow(
                                  color: AppColors.floral.withValues(
                                    alpha: 0.55 + 0.35 * pulse,
                                  ),
                                  blurRadius: 60,
                                  spreadRadius: 6 + 8 * pulse,
                                ),
                              ],
                            ),
                            child: child,
                          ),
                        ),
                      ],
                    ),
                  );
                },
                child: ClipOval(
                  child: Image.asset(
                    'assets/images/logo.png',
                    fit: BoxFit.cover,
                  ),
                ),
              ),
              const SizedBox(height: 22),
              const Text(
                'Welcome to Umbela',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Your sovereign, private photo library',
                style: TextStyle(color: AppColors.lavender, fontSize: 13),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _Step { scan, password, stored }

/// Three steps: no server yet -> only the QR button; server paired -> password
/// (first login only); KEK on the phone -> just the biometric check.
class _Sheet extends StatelessWidget {
  const _Sheet({
    required this.user,
    required this.pass,
    required this.hasPassword,
    required this.isNew,
    required this.pairing,
    required this.canUnlockStored,
    required this.profiles,
    required this.activeId,
    required this.color,
    required this.onColor,
    required this.onSelect,
    required this.onAdd,
    required this.biometric,
    required this.onBiometric,
    required this.loading,
    required this.error,
    required this.onSubmit,
    required this.onUnlockStored,
    required this.onQr,
    required this.onUri,
  });

  final TextEditingController user;
  final TextEditingController pass;

  /// Both the username and the password are filled in.
  final bool hasPassword;

  /// A QR was just scanned and has no profile yet: also ask for the colour.
  final bool isNew;
  final PairingData? pairing;
  final bool canUnlockStored;
  final List<Profile> profiles;
  final String? activeId;
  final ProfileColor color;
  final ValueChanged<ProfileColor> onColor;
  final ValueChanged<Profile> onSelect;
  final VoidCallback onAdd;
  final bool biometric;
  final ValueChanged<bool> onBiometric;
  final bool loading;
  final String? error;
  final VoidCallback onSubmit;
  final VoidCallback onUnlockStored;
  final VoidCallback onQr;
  final VoidCallback onUri;

  _Step get _step => pairing == null
      ? _Step.scan
      : canUnlockStored
      ? _Step.stored
      : _Step.password;

  @override
  Widget build(BuildContext context) {
    final step = _step;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
        24,
        26,
        24,
        20 + MediaQuery.of(context).padding.bottom,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppRadius.r32),
        ),
        boxShadow: [
          BoxShadow(
            color: Color(0x335A2482),
            blurRadius: 30,
            offset: Offset(0, -8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            switch (step) {
              _Step.scan => 'Link your server',
              _Step.password => isNew ? 'Create your login' : 'Sign in',
              _Step.stored => 'Unlock',
            },
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            switch (step) {
              _Step.scan =>
                'Scan the QR code shown by "umbela-cli pair" on your server',
              _Step.password =>
                'Server: ${_short(pairing!.onion)}. Enter your username and password just once.',
              _Step.stored =>
                biometric
                    ? 'Confirm with your fingerprint or face to sign in'
                    : 'Server: ${_short(pairing!.onion)}',
            },
            key: const ValueKey('server-line'),
            style: const TextStyle(fontSize: 12.5, color: AppColors.stem),
          ),
          const SizedBox(height: 18),
          if (step == _Step.password) ...[
            if (isNew) ...[
              _ColorPicker(selected: color, onSelect: onColor),
              const SizedBox(height: 14),
            ],
            TextField(
              key: const ValueKey('field-user'),
              controller: user,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.username],
              style: const TextStyle(fontSize: 14.5, color: AppColors.ink),
              decoration: const InputDecoration(
                hintText: 'Username',
                prefixIcon: Icon(
                  AppIcons.user,
                  size: 20,
                  color: AppColors.stem,
                ),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('field-pass'),
              controller: pass,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) => hasPassword ? onSubmit() : null,
              style: const TextStyle(fontSize: 14.5, color: AppColors.ink),
              decoration: const InputDecoration(
                hintText: 'Password',
                prefixIcon: Icon(
                  AppIcons.lock,
                  size: 20,
                  color: AppColors.stem,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Require biometrics every time',
                    style: TextStyle(fontSize: 13, color: AppColors.ink),
                  ),
                ),
                Switch(
                  key: const ValueKey('switch-biometric'),
                  value: biometric,
                  activeThumbColor: Colors.white,
                  activeTrackColor: AppColors.bulb,
                  onChanged: onBiometric,
                ),
              ],
            ),
          ],
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                error!,
                key: const ValueKey('login-error'),
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppColors.destructive,
                ),
              ),
            ),
          switch (step) {
            _Step.scan => PillButton(
              label: 'Scan QR',
              icon: AppIcons.qrCode,
              onPressed: loading ? null : onQr,
            ),
            _Step.password => PillButton(
              label: loading ? 'Connecting through Tor...' : 'Sign in',
              onPressed: loading || !hasPassword ? null : onSubmit,
            ),
            _Step.stored => PillButton(
              label: loading
                  ? 'Connecting through Tor...'
                  : biometric
                  ? 'Unlock with biometrics'
                  : 'Enter',
              onPressed: loading ? null : onUnlockStored,
            ),
          },
          if (step == _Step.scan) ...[
            const SizedBox(height: 10),
            PillButton(
              label: 'Or paste the URI',
              ghost: true,
              onPressed: loading ? null : onUri,
            ),
          ],
          if (step == _Step.password && !loading) ...[
            const SizedBox(height: 10),
            PillButton(
              label: 'Scan another QR',
              icon: AppIcons.qrCode,
              ghost: true,
              onPressed: onQr,
            ),
          ],
          if (profiles.isNotEmpty) ...[
            const SizedBox(height: 20),
            _ProfileRow(
              profiles: profiles,
              activeId: activeId,
              adding: isNew,
              enabled: !loading,
              onSelect: onSelect,
              onAdd: onAdd,
            ),
          ],
        ],
      ),
    );
  }

  static String _short(String onion) => onion.length <= 22
      ? onion
      : '${onion.substring(0, 8)}…${onion.substring(onion.length - 12)}';
}

/// Arc that spins around the logo while connecting.
class _RingPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        colors: [Colors.white.withValues(alpha: 0), Colors.white],
      ).createShader(rect);
    canvas.drawArc(rect.deflate(2), 0, math.pi * 1.5, false, paint);
  }

  @override
  bool shouldRepaint(_RingPainter old) => false;
}

/// The six colours to pick from for a new profile.
class _ColorPicker extends StatelessWidget {
  const _ColorPicker({required this.selected, required this.onSelect});

  final ProfileColor selected;
  final ValueChanged<ProfileColor> onSelect;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      for (final c in ProfileColor.values)
        GestureDetector(
          key: ValueKey('color-${c.name}'),
          behavior: HitTestBehavior.opaque,
          onTap: () => onSelect(c),
          child: _Ring(
            selected: c == selected,
            size: 40,
            child: Container(
              decoration: BoxDecoration(shape: BoxShape.circle, color: c.color),
            ),
          ),
        ),
    ],
  );
}

/// All profiles on one line, the "new session" QR button pinned at the right end.
class _ProfileRow extends StatelessWidget {
  const _ProfileRow({
    required this.profiles,
    required this.activeId,
    required this.adding,
    required this.enabled,
    required this.onSelect,
    required this.onAdd,
  });

  final List<Profile> profiles;
  final String? activeId;
  final bool adding;
  final bool enabled;
  final ValueChanged<Profile> onSelect;
  final VoidCallback onAdd;

  static const _size = 52.0;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey('profile-row'),
      height: _size + 8,
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: profiles.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (_, i) {
                final p = profiles[i];
                return Tooltip(
                  message: p.name,
                  child: GestureDetector(
                    key: ValueKey('profile-${p.id}'),
                    behavior: HitTestBehavior.opaque,
                    onTap: enabled ? () => onSelect(p) : null,
                    child: _Ring(
                      selected: !adding && p.id == activeId,
                      size: _size,
                      child: ProfileCircle(profile: p, size: _size),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 10),
          Tooltip(
            message: 'New session',
            child: GestureDetector(
              key: const ValueKey('profile-add'),
              behavior: HitTestBehavior.opaque,
              onTap: enabled ? onAdd : null,
              child: _Ring(
                selected: adding,
                size: _size,
                child: Container(
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.inputBg,
                  ),
                  child: const Icon(
                    AppIcons.qrCode,
                    size: 24,
                    color: AppColors.deep,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Circle with a ring around it when selected; the ring's space is reserved
/// either way so nothing jumps.
class _Ring extends StatelessWidget {
  const _Ring({
    required this.selected,
    required this.size,
    required this.child,
  });

  final bool selected;
  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: size + 8,
    height: size + 8,
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(
        color: selected ? AppColors.bulb : Colors.transparent,
        width: 2.5,
      ),
    ),
    child: ClipOval(child: child),
  );
}
