#ifndef RUNNER_WIDGET_SNAPSHOT_STORE_H_
#define RUNNER_WIDGET_SNAPSHOT_STORE_H_

#include "schedule_widget_window.h"

// Disk persistence helpers for the desktop timetable widget, shared by the
// Flutter channel and the detached widget-only host process.
bool LoadWidgetConfigEnabledFromDiskStore();
bool LoadWidgetSnapshotFromDiskStore(ScheduleWidgetSnapshot& out_snapshot);

#endif  // RUNNER_WIDGET_SNAPSHOT_STORE_H_
