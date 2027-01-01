package io.github.nfa04.notation

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.service.quicksettings.TileService
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

// The home-screen widgets and the quick-settings tile. They never open the database: the Flutter side writes today's to-dos as a small
// JSON text (lib/home_widgets/widget_data.dart) that is kept here in the preferences. Every tap is a notation://widget/... (or
// notation://capture) link that the app handles (lib/navigation/navigation_requests.dart, parseLaunchAction).
object WidgetStore {
    private const val PREFS = "notation_home_widgets"
    private const val KEY = "tasks"

    class Task(val id: String, val title: String)

    fun save(context: Context, json: String) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, json).apply()
        refresh(context)
    }

    // the open tasks due today or earlier by the phone's clock now (the text may be from yesterday: the app did not run since)
    fun todaysTasks(context: Context): List<Task> {
        val text = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, null) ?: return emptyList()
        val today = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
        return try {
            val list = JSONObject(text).optJSONArray("tasks") ?: return emptyList()
            (0 until list.length()).map { list.getJSONObject(it) }
                .filter { it.optString("due") <= today } // (the dates are yyyy-MM-dd: text order is date order)
                .map { Task(it.optString("id"), it.optString("title")) }
        } catch (e: Exception) {
            emptyList()
        }
    }

    fun refresh(context: Context) {
        val manager = AppWidgetManager.getInstance(context)
        val ids = manager.getAppWidgetIds(ComponentName(context, ActionsWidget::class.java))
        if (ids.isNotEmpty()) {
            manager.notifyAppWidgetViewDataChanged(ids, R.id.task_list)
            ids.forEach { manager.updateAppWidget(it, ActionsWidget.views(context)) }
        }
    }

    fun link(path: String): Uri = Uri.parse("notation://$path")

    fun open(context: Context, link: Uri, code: Int): PendingIntent {
        val intent = Intent(Intent.ACTION_VIEW, link, context, MainActivity::class.java)
        intent.flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        return PendingIntent.getActivity(context, code, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }
}

// the small widget: two buttons
class ButtonsWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) manager.updateAppWidget(id, views(context))
    }

    companion object {
        fun views(context: Context): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_buttons)
            views.setOnClickPendingIntent(R.id.btn_new, WidgetStore.open(context, WidgetStore.link("widget/new"), 1))
            views.setOnClickPendingIntent(R.id.btn_capture, WidgetStore.open(context, WidgetStore.link("capture"), 2))
            return views
        }
    }
}

// the large widget: two buttons and today's to-dos
class ActionsWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) manager.updateAppWidget(id, views(context, id))
        manager.notifyAppWidgetViewDataChanged(ids, R.id.task_list)
    }

    companion object {
        fun views(context: Context, id: Int = 0): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_actions)
            views.setOnClickPendingIntent(R.id.btn_new, WidgetStore.open(context, WidgetStore.link("widget/new"), 1))
            views.setOnClickPendingIntent(R.id.btn_capture, WidgetStore.open(context, WidgetStore.link("capture"), 2))
            val service = Intent(context, TasksService::class.java)
            service.putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
            service.data = Uri.parse(service.toUri(Intent.URI_INTENT_SCHEME))
            views.setRemoteAdapter(R.id.task_list, service)
            views.setEmptyView(R.id.task_list, R.id.task_empty)
            // a tap on a task: the item adds the link of its own to-do to this template
            val template = Intent(Intent.ACTION_VIEW, null, context, MainActivity::class.java)
            template.flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            views.setPendingIntentTemplate(R.id.task_list, PendingIntent.getActivity(context, 3, template, flags))
            return views
        }
    }
}

class TasksService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = Factory(applicationContext)

    private class Factory(private val context: Context) : RemoteViewsFactory {
        private var tasks: List<WidgetStore.Task> = emptyList()

        override fun onCreate() {}
        override fun onDataSetChanged() {
            tasks = WidgetStore.todaysTasks(context)
        }

        override fun onDestroy() {}
        override fun getCount() = tasks.size
        override fun getViewAt(position: Int): RemoteViews {
            val task = tasks[position]
            val row = RemoteViews(context.packageName, R.layout.widget_task_item)
            row.setTextViewText(R.id.task_title, task.title)
            row.setOnClickFillInIntent(R.id.task_title, Intent().setData(WidgetStore.link("widget/task").buildUpon().appendQueryParameter("id", task.id).build()))
            return row
        }

        override fun getLoadingView(): RemoteViews? = null
        override fun getViewTypeCount() = 1
        override fun getItemId(position: Int) = position.toLong()
        override fun hasStableIds() = false
    }
}

// the "New note" tile of the quick settings
class NewNoteTile : TileService() {
    @Suppress("DEPRECATION")
    override fun onClick() {
        val intent = Intent(Intent.ACTION_VIEW, WidgetStore.link("widget/new"), this, MainActivity::class.java)
        intent.flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 4, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        } else {
            startActivityAndCollapse(intent)
        }
    }
}
