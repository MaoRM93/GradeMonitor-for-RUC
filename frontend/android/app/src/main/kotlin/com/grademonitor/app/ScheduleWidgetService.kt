package com.grademonitor.app

import android.content.Context
import android.content.Intent
import android.view.View
import android.widget.RemoteViews
import android.widget.RemoteViewsService

class ScheduleWidgetService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory {
        return ScheduleRemoteViewsFactory(applicationContext)
    }
}

private class ScheduleRemoteViewsFactory(
    private val context: Context
) : RemoteViewsService.RemoteViewsFactory {

    private var items: List<ScheduleWidgetItem> = emptyList()
    private var cardBackgroundColor: Int = 0

    override fun onCreate() {
        reload()
    }

    override fun onDataSetChanged() {
        reload()
    }

    override fun onDestroy() {
        items = emptyList()
    }

    override fun getCount(): Int = items.size

    override fun getViewAt(position: Int): RemoteViews {
        val rv = RemoteViews(context.packageName, R.layout.widget_schedule_item)
        if (position < 0 || position >= items.size) {
            return rv
        }
        val item = items[position]

        rv.setInt(R.id.widget_card_bg_image, "setColorFilter", cardBackgroundColor)
        rv.setTextViewText(R.id.widget_item_title, item.title)

        val meta = listOf(item.location, item.teacher)
            .filter { it.isNotBlank() }
            .joinToString("  ")
        if (meta.isBlank()) {
            rv.setViewVisibility(R.id.widget_item_meta, View.GONE)
        } else {
            rv.setViewVisibility(R.id.widget_item_meta, View.VISIBLE)
            rv.setTextViewText(R.id.widget_item_meta, meta)
        }

        if (item.isAllDay) {
            rv.setTextViewText(R.id.widget_item_start_time, "全天")
            rv.setViewVisibility(R.id.widget_item_end_time, View.GONE)
        } else {
            rv.setTextViewText(R.id.widget_item_start_time, item.startTimeText)
            rv.setViewVisibility(R.id.widget_item_end_time, View.VISIBLE)
            rv.setTextViewText(R.id.widget_item_end_time, item.endTimeText)
        }

        val fillInIntent = Intent().apply {
            putExtra("route", item.route)
            putExtra("id", item.id)
            putExtra("instanceId", item.instanceId)
            putExtra("dateIso", item.dateIso)
            putExtra("teachingWeek", item.teachingWeek)
            putExtra("fromWidget", true)
        }
        rv.setOnClickFillInIntent(R.id.widget_item_root, fillInIntent)

        return rv
    }

    override fun getLoadingView(): RemoteViews? = null

    override fun getViewTypeCount(): Int = 1

    override fun getItemId(position: Int): Long {
        if (position < 0 || position >= items.size) return position.toLong()
        return items[position].instanceId.hashCode().toLong()
    }

    override fun hasStableIds(): Boolean = true

    private fun reload() {
        val state = ScheduleWidgetSnapshotStore.loadState(context)
        items = state.items
        cardBackgroundColor = state.cardBackgroundColor
    }
}
