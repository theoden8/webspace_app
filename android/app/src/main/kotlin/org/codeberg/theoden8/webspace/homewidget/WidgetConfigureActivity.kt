package org.codeberg.theoden8.webspace.homewidget

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.Intent
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import org.codeberg.theoden8.webspace.R

/**
 * A widget's choices (HSW-005), asked as it is placed and again from the
 * launcher's reconfigure: what its kind asks ([WidgetKind]) of the webspace,
 * the search site and the layout, and its colours.
 */
class WidgetConfigureActivity : Activity() {
    private var widgetId = AppWidgetManager.INVALID_APPWIDGET_ID

    override fun onCreate(savedInstanceState: Bundle?) {
        widgetId = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        val snapshot = HomeWidgetStore.read(this)
        val prefs = WidgetPrefs(this, widgetId)
        val look = WidgetLook.of(this, prefs.style, snapshot)
        val p = look.now
        setTheme(if (look.nightNow) android.R.style.Theme_DeviceDefault_NoActionBar else android.R.style.Theme_DeviceDefault_Light_NoActionBar)
        super.onCreate(savedInstanceState)
        setResult(RESULT_CANCELED, done())
        // Exported for the launcher: an id that is not one of ours is refused.
        val kind = WidgetKind.of(AppWidgetManager.getInstance(this).getAppWidgetInfo(widgetId)?.provider)
        if (kind == null) {
            finish()
            return
        }

        val list = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(12), dp(20), dp(20))
        }
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(p.surface)
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { v, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            WindowInsetsCompat.CONSUMED
        }
        root.addView(TextView(this).apply {
            setText(R.string.home_widget_configure_title)
            setTextColor(p.text)
            textSize = 22f
            typeface = Typeface.DEFAULT_BOLD
            setPadding(dp(20), dp(18), dp(20), dp(4))
        })
        root.addView(ScrollView(this).apply { addView(list) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        if (snapshot.sites.isEmpty()) {
            list.addView(note(R.string.home_widget_empty, p))
        }
        if (kind.asksSpace) {
            val options = listOf<Pair<String?, String>>(null to getString(R.string.home_widget_follow_app_space)) +
                snapshot.spaces.map { it.id to it.name }
            choose(list, p, R.string.home_widget_config_space, options, prefs.space) { prefs.space = it }
        }
        if (kind.asksSearch) {
            val options = listOf<Pair<String?, String>>(null to getString(R.string.home_widget_follow_app_search)) +
                snapshot.searches.mapNotNull { s -> snapshot.site(s.siteId)?.let { s.siteId to it.name } }
            choose(list, p, R.string.home_widget_config_search, options, prefs.searchSite) { prefs.searchSite = it }
            if (snapshot.searches.isEmpty()) list.addView(note(R.string.home_widget_no_search, p))
        }
        if (kind.asksLayout) {
            choose(
                list, p, R.string.home_widget_config_layout,
                listOf(WidgetLayout.grid.name to getString(R.string.home_widget_layout_grid), WidgetLayout.rows.name to getString(R.string.home_widget_layout_rows)),
                prefs.layout.name,
            ) { v -> prefs.layout = WidgetLayout.entries.first { it.name == v } }
        }
        val styles = buildList {
            add(WidgetStyle.app.name to getString(R.string.home_widget_style_app))
            add(WidgetStyle.light.name to getString(R.string.home_widget_style_light))
            add(WidgetStyle.dark.name to getString(R.string.home_widget_style_dark))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) add(WidgetStyle.wallpaper.name to getString(R.string.home_widget_style_wallpaper))
        }
        choose(list, p, R.string.home_widget_config_style, styles, prefs.style.name) { v ->
            prefs.style = WidgetStyle.entries.first { it.name == v }
        }

        root.addView(TextView(this).apply {
            setText(R.string.home_widget_config_done)
            setTextColor(p.onAccent)
            textSize = 15f
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            background = GradientDrawable().apply { cornerRadius = dp(24).toFloat(); setColor(p.accent) }
            setOnClickListener {
                HomeWidgetProvider.refresh(this@WidgetConfigureActivity, widgetId)
                setResult(RESULT_OK, done())
                finish()
            }
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(48)).apply { setMargins(dp(20), dp(8), dp(20), dp(16)) })
        setContentView(root)
        // The window has no decor view, so no insets controller, until it has content.
        WindowCompat.getInsetsController(window, window.decorView).isAppearanceLightStatusBars = !look.nightNow
    }

    private fun done() = Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId)

    private fun choose(
        list: LinearLayout,
        p: Palette,
        title: Int,
        options: List<Pair<String?, String>>,
        current: String?,
        save: (String?) -> Unit,
    ) {
        list.addView(TextView(this).apply {
            setText(title)
            setTextColor(p.accent)
            textSize = 13f
            typeface = Typeface.DEFAULT_BOLD
            setPadding(0, dp(18), 0, dp(4))
        })
        val group = RadioGroup(this)
        val chosen = options.indexOfFirst { it.first == current }.coerceAtLeast(0)
        for ((i, option) in options.withIndex()) {
            // Each button saves its own option: an index read back from a
            // view id would need ids unique across the screen's groups.
            val button = RadioButton(this)
            button.text = option.second
            button.setTextColor(p.text)
            button.textSize = 15f
            button.setPadding(dp(8), dp(10), 0, dp(10))
            button.setOnClickListener { save(option.first) }
            group.addView(button)
            button.isChecked = i == chosen
        }
        list.addView(group)
    }

    private fun note(text: Int, p: Palette) = TextView(this).apply {
        setText(text)
        setTextColor(p.subtext)
        textSize = 13f
        setPadding(0, dp(10), 0, 0)
    }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()
}
