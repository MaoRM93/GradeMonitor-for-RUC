/// OAuth 认证相关 URL 配置。
///
/// 1:1 移植自 `backend/auth/oauth.py`。
library;

/// RUC 传统 v.ruc.edu.cn OAuth2 认证 URL 常量集合。
class OAuthHelper {
  OAuthHelper._();

  /// 获取验证码（预留）。
  static const String captchaUrl = 'https://v.ruc.edu.cn/auth/captcha';

  /// 登录接口。
  static const String loginUrl = 'https://v.ruc.edu.cn/auth/login';

  /// OAuth 授权 URL（redirect_uri 指向教务系统回调）。
  static const String authorizeUrl =
      'https://v.ruc.edu.cn/oauth2/authorize'
      '?response_type=code'
      '&scope=all'
      '&state=yourstate'
      '&client_id=5d25ae5b90f4d14aa601ede8.ruc'
      '&redirect_uri=https://jw.ruc.edu.cn/secService/oauthlogin';

  /// 认证登录页面 URL（proxy 模式）。
  static const String authLoginUrl =
      'https://v.ruc.edu.cn/auth/login'
      '?proxy=true'
      '&redirect_uri=https://v.ruc.edu.cn/oauth2/authorize'
      '?response_type=code'
      '&scope=all'
      '&state=yourstate'
      '&client_id=5d25ae5b90f4d14aa601ede8.ruc'
      '&redirect_uri=https://jw.ruc.edu.cn/secService/oauthlogin';
}
