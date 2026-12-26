#ifndef RUNNER_WIDGET_HOST_IPC_H_
#define RUNNER_WIDGET_HOST_IPC_H_

namespace widget_host_ipc {

// Named objects shared between the main app and the detached widget host
// process (used by "退出但保留小组件").
constexpr wchar_t kMutexName[] =
    L"Local\\GradeMonitor-WidgetHost-7B8A9C0D1E2F3A4B5C6D7E8F9A0B1C2D";
constexpr wchar_t kExitEventName[] =
    L"Local\\GradeMonitor-WidgetHostExit-7B8A9C0D1E2F3A4B5C6D7E8F9A0B1C2D";
constexpr wchar_t kReadyEventName[] =
    L"Local\\GradeMonitor-WidgetHostReady-7B8A9C0D1E2F3A4B5C6D7E8F9A0B1C2D";
constexpr wchar_t kWidgetOnlyArg[] = L"--widget-only";

}  // namespace widget_host_ipc

#endif  // RUNNER_WIDGET_HOST_IPC_H_
