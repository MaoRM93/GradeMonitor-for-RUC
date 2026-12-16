import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/views/navigation/app_navigation.dart';

void main() {
  test('仅 macOS 宽屏主界面启用侧栏透明材质', () {
    expect(
      shouldUseSidebarGlass(
        isMacOS: true,
        compact: false,
        welcomePhase: 'main',
        sideNavEnabled: true,
      ),
      isTrue,
    );
  });

  test('非 macOS 桌面（含 Windows）不启用侧栏透明材质', () {
    expect(
      shouldUseSidebarGlass(
        isMacOS: false,
        compact: false,
        welcomePhase: 'main',
        sideNavEnabled: true,
      ),
      isFalse,
    );
  });

  test('macOS 的紧凑布局、欢迎流程与侧栏关闭时均不使用透明材质', () {
    expect(
      shouldUseSidebarGlass(
        isMacOS: true,
        compact: true,
        welcomePhase: 'main',
        sideNavEnabled: true,
      ),
      isFalse,
    );
    expect(
      shouldUseSidebarGlass(
        isMacOS: true,
        compact: false,
        welcomePhase: 'welcome',
        sideNavEnabled: true,
      ),
      isFalse,
    );
    expect(
      shouldUseSidebarGlass(
        isMacOS: true,
        compact: false,
        welcomePhase: 'main',
        sideNavEnabled: false,
      ),
      isFalse,
    );
  });
}
