import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../privacy_content.dart';
import '../app_theme.dart';

class PrivacyLink extends StatelessWidget {
  const PrivacyLink({super.key, this.compact = false});
  final bool compact;
  @override
  Widget build(BuildContext context) {
    void open() => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const _PrivacyPage()));
    const label = Text('プライバシーポリシー');
    if (compact) {
      return TextButton(
        onPressed: open,
        style: TextButton.styleFrom(foregroundColor: AppColors.muted),
        child: label,
      );
    }
    return ListTile(
      leading: const Icon(Icons.privacy_tip_outlined, color: AppColors.accent),
      title: label,
      trailing: const Icon(Icons.chevron_right_rounded, color: AppColors.muted),
      onTap: open,
    );
  }
}

class _PrivacyPage extends StatelessWidget {
  const _PrivacyPage();
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.background,
    appBar: AppBar(
      title: const Text('プライバシーポリシー'),
      backgroundColor: AppColors.background,
      surfaceTintColor: Colors.transparent,
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
        children: [
          const Text(
            'Cowlog　2026年12月14日 更新',
            style: TextStyle(color: AppColors.muted),
          ),
          for (final section in privacySections) ...[
            Padding(
              padding: const EdgeInsets.only(top: 24, bottom: 8),
              child: Text(
                section[0],
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            SelectableText(
              section[1],
              style: const TextStyle(height: 1.65, fontSize: 15),
            ),
          ],
          for (final link in {
            'メールで問い合わせる': 'mailto:pxiaxiang@gmail.com?subject=Cowlog',
            'Webで確認する':
                'https://ni4k2ij5gk.execute-api.ap-northeast-1.amazonaws.com/privacy.html',
          }.entries)
            TextButton(
              onPressed: () async {
                try {
                  if (await launchUrl(
                    Uri.parse(link.value),
                    mode: LaunchMode.externalApplication,
                  )) {
                    return;
                  }
                } catch (_) {}
                if (context.mounted) {
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(SnackBar(content: Text(link.value)));
                }
              },
              child: Text(link.key),
            ),
        ],
      ),
    ),
  );
}
