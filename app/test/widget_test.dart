import 'package:flutter_test/flutter_test.dart';
import 'package:zymo_call/config/app_info.dart';

void main() {
  test('AppInfo metadata is configured', () {
    expect(AppInfo.appName, 'Zymo Call');
    expect(AppInfo.version, isNotEmpty);
  });
}
