import 'package:flutter/material.dart';

import '../auth/douban_account_controller.dart';

/// Temporary route shown when the operating system hands a Douban login
/// callback back to the app.
class DoubanLoginCallbackPage extends StatefulWidget {
  const DoubanLoginCallbackPage({
    super.key,
    required this.uri,
    required this.accountController,
  });

  final Uri uri;
  final DoubanAccountController accountController;

  @override
  State<DoubanLoginCallbackPage> createState() =>
      _DoubanLoginCallbackPageState();
}

class _DoubanLoginCallbackPageState extends State<DoubanLoginCallbackPage> {
  String _status = '正在接收豆瓣登录回调…';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _consumeCallback());
  }

  Future<void> _consumeCallback() async {
    String message;
    try {
      final callback =
          await widget.accountController.acceptLoginCallback(widget.uri);
      if (callback == null) {
        message = '登录回调无效或缺少会话信息';
      } else if (widget.accountController.isSessionVerified) {
        message = '豆瓣登录成功，服务器已确认当前会话';
      } else {
        message = widget.accountController.verificationMessage ??
            '登录会话已保存，服务器状态尚未确认';
      }
    } catch (_) {
      message = '无法安全保存登录会话，请重新尝试登录';
    }

    if (!mounted) return;
    setState(() => _status = message);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.pop();
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('豆瓣登录')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(_status, textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      );
}
