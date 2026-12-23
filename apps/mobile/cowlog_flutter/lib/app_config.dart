/// Only public endpoints and the Cognito public client ID belong in a build.
class AppConfig {
  static const demoMode = bool.fromEnvironment('COWLOG_DEMO');
  static const apiUrl = String.fromEnvironment(
    'COWLOG_API_URL',
    defaultValue:
        'https://kg2mrc3hwe.execute-api.ap-northeast-1.amazonaws.com/mobile/',
  );
  static const clientId = String.fromEnvironment(
    'COWLOG_CLIENT_ID',
    defaultValue: '7bkervish6idke4ndv65hft83i',
  );
  static const region = String.fromEnvironment(
    'COWLOG_REGION',
    defaultValue: 'ap-northeast-1',
  );
}
