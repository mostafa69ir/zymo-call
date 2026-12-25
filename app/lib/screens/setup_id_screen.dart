import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/recovery_service.dart';
import '../services/signaling_service.dart';
import '../services/terms_service.dart';
import '../services/user_identity_service.dart';
import '../theme/app_theme.dart';
import '../widgets/zymo_logo.dart';

/// First-launch onboarding screen where the user chooses and claims their
/// unique permanent 4-to-6 digit Personal ID.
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

  bool _agreed = false;

  Future<void> _save() async {
    if (!_agreed) {
      setState(() => _errorText = 'Please agree to the Terms of Use first.');
      return;
    }
    await TermsService.accept();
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

  Future<void> _showRestoreDialog() async {
    final idController = TextEditingController();
    final codeController = TextEditingController();
    String? error;
    var busy = false;

    final restoredId = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          Future<void> submit() async {
            final id = idController.text.trim();
            if (!UserIdentityService.isValidPersonalId(id)) {
              setDialogState(() => error = 'Enter your 4 to 6 digit Personal ID.');
              return;
            }
            setDialogState(() {
              busy = true;
              error = null;
            });
            try {
              await RecoveryService.instance.recover(id, codeController.text);
              if (dialogContext.mounted) Navigator.of(dialogContext).pop(id);
            } on RecoveryError catch (e) {
              setDialogState(() {
                busy = false;
                error = e.message;
              });
            }
          }

          return AlertDialog(
            title: const Text('Restore your account'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Enter your Personal ID and the recovery code you saved when you set up account recovery.',
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: idController,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(
                      labelText: 'Personal ID',
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: codeController,
                    textCapitalization: TextCapitalization.characters,
                    autocorrect: false,
                    enableSuggestions: false,
                    style: const TextStyle(fontFamily: 'monospace', letterSpacing: 1),
                    decoration: const InputDecoration(
                      labelText: 'Recovery code',
                      hintText: 'XXXX-XXXX-XXXX-XXXX-XXXX-XXXX',
                    ),
                    onSubmitted: (_) => busy ? null : submit(),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      error!,
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: busy ? null : () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: busy ? null : submit,
                child: Text(busy ? 'Restoring...' : 'Restore'),
              ),
            ],
          );
        },
      ),
    );

    // Controllers are left to the garbage collector: the dialog may still be
    // animating out and using them at this point.
    if (restoredId != null && mounted) widget.onPersonalIdSaved(restoredId);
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
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Center(child: ZymoLogo(size: 72, withShadow: true)),
                      const SizedBox(height: 20),
                      Text(
                        'Welcome to Zymo Call',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Choose your unique 4 to 6 digit Personal ID to start messaging and calling.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 28),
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
                          labelText: 'Personal ID',
                          counterText: '',
                          errorText: _errorText,
                          suffixIcon: IconButton(
                            tooltip: 'Generate random ID',
                            onPressed: _randomize,
                            icon: const Icon(Icons.shuffle_rounded),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Checkbox(
                            value: _agreed,
                            onChanged: (v) => setState(() {
                              _agreed = v ?? false;
                              if (_agreed) _errorText = null;
                            }),
                          ),
                          const Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(top: 12),
                              child: TermsText(prefix: 'I agree to the '),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      FilledButton(
                        onPressed: _saving ? null : _save,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.emerald,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Text(
                          _saving ? 'Checking availability...' : 'Continue',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextButton.icon(
                        onPressed: _saving ? null : _showRestoreDialog,
                        icon: const Icon(Icons.restore_rounded, size: 20),
                        label: const Text('I already have an ID: restore with recovery code'),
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
