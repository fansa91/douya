import 'package:flutter/material.dart';

import '../auth/douban_account_controller.dart';

/// Direct account/password login with an in-app SMS second-factor step.
/// TextEditingControllers are disposed with this route; credentials and code
/// are passed only to controller methods and are never persisted here.
class DoubanLoginPage extends StatefulWidget {
  const DoubanLoginPage({super.key, required this.accountController});

  final DoubanAccountController accountController;

  @override
  State<DoubanLoginPage> createState() => _DoubanLoginPageState();
}

class _DoubanLoginPageState extends State<DoubanLoginPage> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _phoneCode = TextEditingController();

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _phoneCode.dispose();
    super.dispose();
  }

  Future<void> _submitPassword() async {
    final username = _username.text.trim();
    final password = _password.text;
    _password.clear();
    final succeeded = await widget.accountController.loginWithPassword(
      username: username,
      password: password,
    );
    if (succeeded && mounted) Navigator.of(context).pop();
  }

  Future<void> _submitPhoneCode() async {
    final code = _phoneCode.text;
    _phoneCode.clear();
    final succeeded = await widget.accountController.verifyPhoneCode(code);
    if (succeeded && mounted) Navigator.of(context).pop();
  }

  Future<void> _openOfficialLogin() async {
    final opened = await widget.accountController.beginLogin();
    if (!mounted) return;
    final message = widget.accountController.loginErrorMessage ??
        (opened ? '已打开豆瓣官方网页登录页。' : '无法打开豆瓣登录页。');
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.accountController;
    return Scaffold(
      appBar: AppBar(title: const Text('豆瓣账号登录')),
      body: AnimatedBuilder(
        animation: account,
        builder: (context, _) {
          final waitingForCode = account.isWaitingForPhoneCode;
          final busy = account.isLoggingIn ||
              account.isRequestingPhoneCode ||
              account.isVerifyingPhoneCode;
          return SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: ListView(
                  padding: const EdgeInsets.all(24),
                  shrinkWrap: true,
                  children: [
                    Icon(
                      waitingForCode ? Icons.sms_outlined : Icons.lock_outline,
                      size: 44,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      waitingForCode ? '完成短信验证' : '使用豆瓣账号密码登录',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      waitingForCode
                          ? '豆瓣检测到需要额外验证。验证码会发送到豆瓣账号绑定的手机号；douya 不会读取或显示完整手机号。'
                          : '密码通过 HTTPS 直接提交给豆瓣登录接口，不会保存在 douya。登录令牌保存在设备安全存储中。',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    if (!waitingForCode) ...[
                      if (!account.hasOAuthCredentials)
                        const _ConfigurationNotice(
                          text:
                              '当前构建未配置 DOUBAN_OAUTH_CLIENT_ID 和 DOUBAN_OAUTH_CLIENT_SECRET，暂不能使用账号密码登录。',
                        )
                      else if (!account.canVerifySession)
                        const _ConfigurationNotice(
                          text:
                              '当前构建未启用 Frodo API 凭据，无法核验登录会话；如构建时用空的 DOUBAN_API_KEY 或 DOUBAN_API_SECRET 覆盖默认值，请移除后重新构建。',
                        )
                      else if (!account.canRequestPhoneCode)
                        const _ConfigurationNotice(
                          text:
                              '当前构建的 Frodo API key 为空，无法自动请求短信验证码；如构建时用空的 DOUBAN_API_KEY 覆盖默认值，请移除后重新构建。',
                        ),
                      const SizedBox(height: 12),
                      AutofillGroup(
                        child: Column(
                          children: [
                            TextField(
                              controller: _username,
                              autofocus: true,
                              keyboardType: TextInputType.text,
                              textInputAction: TextInputAction.next,
                              autofillHints: const [AutofillHints.username],
                              decoration: const InputDecoration(
                                labelText: '豆瓣账号（手机号、邮箱或用户名）',
                                border: OutlineInputBorder(),
                              ),
                              onSubmitted: (_) =>
                                  FocusScope.of(context).nextFocus(),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _password,
                              obscureText: true,
                              textInputAction: TextInputAction.done,
                              autofillHints: const [AutofillHints.password],
                              decoration: const InputDecoration(
                                labelText: '密码',
                                border: OutlineInputBorder(),
                              ),
                              onSubmitted: (_) {
                                if (account.canLoginWithPassword && !busy) {
                                  _submitPassword();
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                      if (account.loginErrorMessage != null) ...[
                        const SizedBox(height: 12),
                        _InlineMessage(
                          text: account.loginErrorMessage!,
                          isError: true,
                        ),
                      ],
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: !account.canLoginWithPassword || busy
                            ? null
                            : _submitPassword,
                        icon: account.isLoggingIn
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.login),
                        label: Text(account.isLoggingIn ? '正在登录…' : '登录'),
                      ),
                    ] else ...[
                      if (account.phoneVerificationMessage != null) ...[
                        _InlineMessage(
                          text: account.phoneVerificationMessage!,
                          isError: !account.phoneCodeSent &&
                              !account.isRequestingPhoneCode,
                        ),
                        const SizedBox(height: 12),
                      ],
                      TextField(
                        controller: _phoneCode,
                        autofocus: true,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(
                          labelText: '短信验证码',
                          border: OutlineInputBorder(),
                        ),
                        onSubmitted: (_) {
                          if (account.phoneCodeSent && !busy) {
                            _submitPhoneCode();
                          }
                        },
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: !account.phoneCodeSent || busy
                            ? null
                            : _submitPhoneCode,
                        icon: account.isVerifyingPhoneCode
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.verified_user_outlined),
                        label: Text(
                          account.isVerifyingPhoneCode ? '正在验证…' : '验证并登录',
                        ),
                      ),
                      TextButton.icon(
                        onPressed: busy || !account.canRequestPhoneCode
                            ? null
                            : account.requestPhoneCode,
                        icon: const Icon(Icons.refresh),
                        label: Text(account.isRequestingPhoneCode
                            ? '正在重新发送…'
                            : '重新发送验证码'),
                      ),
                      TextButton(
                        onPressed:
                            busy ? null : account.cancelPhoneVerification,
                        child: const Text('取消短信验证'),
                      ),
                    ],
                    const SizedBox(height: 20),
                    const Divider(),
                    TextButton.icon(
                      onPressed: busy ? null : _openOfficialLogin,
                      icon: const Icon(Icons.open_in_browser),
                      label: const Text('改用豆瓣官方网页登录'),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '账号密码和短信验证码只在当前登录请求中使用，不会写入 douya 的本地设置或日志。若豆瓣要求图形验证码，请改用官方网页登录。',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ConfigurationNotice extends StatelessWidget {
  const _ConfigurationNotice({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text(text),
          ),
        ),
      );
}

class _InlineMessage extends StatelessWidget {
  const _InlineMessage({required this.text, required this.isError});

  final String text;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: isError ? colors.errorContainer : colors.secondaryContainer,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          text,
          style: TextStyle(
            color:
                isError ? colors.onErrorContainer : colors.onSecondaryContainer,
          ),
        ),
      ),
    );
  }
}
