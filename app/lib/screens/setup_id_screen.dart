import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/signaling_service.dart';
import '../services/user_identity_service.dart';

/// First-launch onboarding screen where the user chooses and saves their
/// permanent 4-to-6 digit Personal ID.
class SetupIdScreen extends StatefulWidget {
  const SetupIdScreen({
    super.key,
    required this.onPersonalIdSaved,
  });

  final void Function(String personalId) onPersonalIdSaved;

  @override
  State<SetupIdScreen> createState() => _SetupIdScreenState();
}

class _SetupIdScreenState extends State<SetupIdScreen> {
  final TextEditingController _controller = TextEditingController();
  String? _errorText;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _controller.text = UserIdentityService.generateSuggestedId();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _randomize() {
    setState(() {
      _controller.text = UserIdentityService.generateSuggestedId();
      _errorText = null;
    });
  }

  Future<void> _save() async {
    final value = _controller.text.trim();
    if (!UserIdentityService.isValidPersonalId(value)) {
      setState(() {
        _errorText = 'Please enter a 4 to 6 digit numeric ID.';
      });
      return;
    }

    setState(() {
      _saving = true;
      _errorText = null;
    });

    final deviceId = await UserIdentityService.getOrCreateDeviceId();
    final claimResult = await SignalingService.instance.claimPersonalId(
      personalId: value,
      deviceId: deviceId,
    );

    if (!mounted) return;
    if (!claimResult.ok) {
      setState(() {
        _saving = false;
        _errorText = claimResult.message ?? 'This Personal ID is already taken.';
      });
      return;
    }

    await UserIdentityService.savePersonalId(value);
    if (!mounted) return;
    widget.onPersonalIdSaved(value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(24),
                  side: BorderSide(color: colorScheme.outlineVariant),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        Icons.perm_phone_msg_rounded,
                        size: 52,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Choose Your Personal ID',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Pick a permanent 4 to 6 digit number so friends can call you directly on iOS, Android, or Web.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 24),
                      TextField(
                        controller: _controller,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        maxLength: 6,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        style: theme.textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                          letterSpacing: 6,
                        ),
                        onChanged: (_) {
                          if (_errorText != null) {
                            setState(() => _errorText = null);
                          }
                        },
                        onSubmitted: (_) => _save(),
                        decoration: InputDecoration(
                          labelText: 'Personal ID (4–6 digits)',
                          counterText: '',
                          errorText: _errorText,
                          suffixIcon: IconButton(
                            tooltip: 'Generate random ID',
                            onPressed: _randomize,
                            icon: const Icon(Icons.casino_rounded),
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        onPressed: _saving ? null : _save,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        icon: const Icon(Icons.check_circle_outline_rounded),
                        label: Text(
                          _saving ? 'Saving...' : 'Save Personal ID',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
