import 'privacy.dart';
import 'package:flutter/material.dart';
import '../app_theme.dart';
import '../services/member.dart';

enum _Stage { login, firstPassword, forgot, reset }

class MemberLogin extends StatefulWidget {
  const MemberLogin({
    super.key,
    required this.onLogin,
    required this.onDemo,
    this.notice,
  });
  final Future<void> Function(Member) onLogin;
  final VoidCallback onDemo;
  final String? notice;
  @override
  State<MemberLogin> createState() => _MemberLoginState();
}

class _MemberLoginState extends State<MemberLogin> {
  final email = TextEditingController(),
      password = TextEditingController(),
      code = TextEditingController();
  var stage = _Stage.login;
  String session = '';
  late String? message = widget.notice;
  bool busy = false, hidden = true;
  @override
  void dispose() {
    email.dispose();
    password.dispose();
    code.dispose();
    super.dispose();
  }

  void change(_Stage next, [String? notice]) {
    setState(() {
      stage = next;
      message = notice;
      password.clear();
      code.clear();
      hidden = true;
    });
  }

  Future<void> submit() async {
    if (busy) return;
    final address = email.text.trim().toLowerCase();
    if (!address.contains('@') ||
        (stage != _Stage.forgot && password.text.isEmpty)) {
      setState(() => message = 'メールアドレスと入力内容をご確認ください。');
      return;
    }
    setState(() {
      busy = true;
      message = null;
    });
    try {
      Map<String, dynamic> data;
      switch (stage) {
        case _Stage.login:
          data = await Cognito.call('InitiateAuth', {
            'AuthFlow': 'USER_PASSWORD_AUTH',
            'AuthParameters': {'USERNAME': address, 'PASSWORD': password.text},
          });
        case _Stage.firstPassword:
          data = await Cognito.call('RespondToAuthChallenge', {
            'Session': session,
            'ChallengeName': 'NEW_PASSWORD_REQUIRED',
            'ChallengeResponses': {
              'USERNAME': address,
              'NEW_PASSWORD': password.text,
            },
          });
        case _Stage.forgot:
          await Cognito.call('ForgotPassword', {'Username': address});
          if (mounted) change(_Stage.reset);
          return;
        case _Stage.reset:
          await Cognito.call('ConfirmForgotPassword', {
            'Username': address,
            'ConfirmationCode': code.text.trim(),
            'Password': password.text,
          });
          if (mounted) change(_Stage.login, '新しいパスワードでログインしてください。');
          return;
      }
      if (!mounted) return;
      if (data['ChallengeName'] == 'NEW_PASSWORD_REQUIRED') {
        session = data['Session'];
        change(_Stage.firstPassword);
        return;
      }
      final result = data['AuthenticationResult'];
      final user = Member(address, result['RefreshToken'])..accept(result);
      try {
        await user.verify();
        if (mounted) await widget.onLogin(user);
      } catch (_) {
        user.close();
        rethrow;
      }
    } on SignInError catch (e) {
      if (!mounted) return;
      message = switch (e.code) {
        'InvalidPasswordException' => '12文字以上で英大文字・小文字・数字・記号を含めてください。',
        'CodeMismatchException' ||
        'ExpiredCodeException' => '確認コードか有効期限をご確認ください。',
        'LimitExceededException' ||
        'TooManyRequestsException' => '時間をおいて再度お試しください。',
        _ => 'ログイン情報または招待の有効期限をご確認ください。',
      };
      if (stage == _Stage.firstPassword && e.code == 'NotAuthorizedException') {
        change(_Stage.login, message);
      }
    } catch (_) {
      message = '接続できませんでした。もう一度お試しください。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final login = stage == _Stage.login, forgot = stage == _Stage.forgot;
    final title = switch (stage) {
      _Stage.login => 'ログイン',
      _Stage.firstPassword => 'パスワードを設定',
      _Stage.forgot => '確認コードを送信',
      _Stage.reset => 'パスワードを再設定',
    };
    InputDecoration field(String label, IconData icon) => InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon, size: 21),
      filled: true,
      fillColor: AppColors.faint.withValues(alpha: .24),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide.none,
      ),
    );
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 410),
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Image.asset(
                        'assets/images/cow_tab.png',
                        width: 52,
                        height: 52,
                        color: AppColors.accent,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      login ? 'Cowlog' : title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -1,
                      ),
                    ),
                    const SizedBox(height: 36),
                    TextField(
                      controller: email,
                      enabled: !busy && (login || forgot),
                      autofillHints: const [AutofillHints.username],
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      decoration: field('メールアドレス', Icons.mail_outline),
                    ),
                    if (stage == _Stage.reset) ...[
                      const SizedBox(height: 12),
                      TextField(
                        controller: code,
                        enabled: !busy,
                        keyboardType: TextInputType.number,
                        autofillHints: const [AutofillHints.oneTimeCode],
                        decoration: field('メールの確認コード', Icons.pin_outlined),
                      ),
                    ],
                    if (!forgot) ...[
                      const SizedBox(height: 12),
                      TextField(
                        controller: password,
                        enabled: !busy,
                        obscureText: hidden,
                        autocorrect: false,
                        enableSuggestions: false,
                        autofillHints: [
                          login
                              ? AutofillHints.password
                              : AutofillHints.newPassword,
                        ],
                        onSubmitted: (_) => submit(),
                        decoration:
                            field(
                              login ? 'パスワード' : '新しいパスワード',
                              Icons.lock_outline,
                            ).copyWith(
                              suffixIcon: IconButton(
                                tooltip: hidden ? '表示' : '隠す',
                                onPressed: () =>
                                    setState(() => hidden = !hidden),
                                icon: Icon(
                                  hidden
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  size: 20,
                                ),
                              ),
                            ),
                      ),
                      if (!login)
                        const Padding(
                          padding: EdgeInsets.only(top: 10),
                          child: Text('12文字以上で英大文字・小文字・数字・記号を含めてください。'),
                        ),
                    ],
                    if (message != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(
                          message!,
                          style: const TextStyle(color: AppColors.accent),
                        ),
                      ),
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: busy ? null : submit,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.accent,
                        minimumSize: const Size.fromHeight(52),
                      ),
                      child: Text(busy ? '確認中…' : title),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => change(login ? _Stage.forgot : _Stage.login),
                      child: Text(
                        login ? 'パスワードを忘れた場合' : 'ログインに戻る',
                        style: const TextStyle(color: AppColors.muted),
                      ),
                    ),
                    if (login) ...[
                      const SizedBox(height: 30),
                      OutlinedButton(
                        onPressed: busy ? null : widget.onDemo,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.ink,
                          minimumSize: const Size.fromHeight(50),
                          side: const BorderSide(color: AppColors.line),
                        ),
                        child: const Text('デモモードで試す'),
                      ),
                      const PrivacyLink(compact: true),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
