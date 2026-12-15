package org.codeberg.theoden8.webspace.homewidget

import android.appwidget.AppWidgetManager
import android.app.Activity
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.text.Editable
import android.text.InputType
import android.text.TextUtils
import android.text.TextWatcher
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import org.codeberg.theoden8.webspace.R

/**
 * The panel a folder tile opens over the home screen (HSW-004): a webspace's
 * sites, as the library's open folder shows them, with the other webspaces a
 * tap away and a search field over them. A tap outside closes it; a site
 * opens the app on it.
 */
class WidgetFolderActivity : Activity() {
    private lateinit var snapshot: HomeWidgetSnapshot
    private lateinit var palette: Palette
    private var dark = false
    private var spaceId: String? = null
    private var widgetId = 0
    private var keepsPick = true
    private lateinit var body: LinearLayout
    private lateinit var field: EditText
    private lateinit var list: SearchList

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        widgetId = intent.getIntExtra(WidgetIntents.EXTRA_ID, 0)
        val tapped = intent.getStringExtra(WidgetIntents.EXTRA_SPACE)
        val from = WidgetKind.of(AppWidgetManager.getInstance(this).getAppWidgetInfo(widgetId)?.provider)
        if (tapped != null && from == WidgetKind.search && SearchWidget.tapFolder(this, widgetId, tapped) != SearchWidget.FolderTap.panel) {
            finish()
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
            return
        }
        snapshot = HomeWidgetStore.read(this)
        val prefs = WidgetPrefs(this, widgetId)
        val look = WidgetLook.of(this, prefs.style, snapshot)
        palette = look.now
        dark = look.nightNow
        val named = tapped
        keepsPick = named == null
        spaceId = snapshot.spaceOrAll(named ?: prefs.space)?.id
        list = SearchList(this, snapshot, palette, dark) { startActivity(it); finish() }
        list.search = snapshot.searchOf(prefs.searchSite)
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_HIDDEN or WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        if (SearchList.blocksCapture(this)) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        window.setBackgroundDrawable(ColorDrawable(0x00000000))
        window.addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        // A window's dim defaults to 1.0, black: only a theme that dims sets less.
        window.setDimAmount(DIM)

        val scrim = FrameLayout(this).apply { setOnClickListener { finish() } }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply { cornerRadius = dp(32).toFloat(); setColor(palette.surface) }
            setPadding(dp(18), dp(18), dp(18), dp(14))
            isClickable = true
            elevation = dp(12).toFloat()
        }
        body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        card.addView(fieldRow())
        card.addView(body)
        scrim.addView(card, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER).apply {
            setMargins(dp(8), dp(16), dp(8), dp(16))
        })
        setContentView(scrim)
        draw()
    }

    private fun fieldRow(): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = GradientDrawable().apply { cornerRadius = dp(24).toFloat(); setColor(palette.field) }
            setPadding(dp(14), 0, dp(6), 0)
        }
        row.addView(ImageView(this).apply {
            setImageResource(R.drawable.ic_widget_search)
            setColorFilter(palette.subtext)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LinearLayout.LayoutParams(dp(22), dp(22)))
        field = EditText(this).apply {
            hint = getString(R.string.home_widget_search_hint)
            setHintTextColor(palette.subtext)
            setTextColor(palette.text)
            background = null
            setSingleLine()
            textSize = 15f
            setPadding(dp(10), 0, dp(10), 0)
            imeOptions = EditorInfo.IME_ACTION_GO or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            setOnEditorActionListener { _, action, event ->
                val enter = action == EditorInfo.IME_ACTION_GO ||
                    (event?.keyCode == KeyEvent.KEYCODE_ENTER && event.action == KeyEvent.ACTION_DOWN)
                if (enter) list.enter()
                enter
            }
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
                override fun afterTextChanged(s: Editable?) = draw()
            })
        }
        row.addView(field, LinearLayout.LayoutParams(0, dp(48), 1f))
        return LinearLayout(this).apply {
            setPadding(0, 0, 0, dp(10))
            addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
    }

    private fun draw() {
        body.removeAllViews()
        val typed = field.text.toString()
        if (typed.isNotBlank()) {
            list.show(typed)
            (list.view.parent as? ViewGroup)?.removeView(list.view)
            body.addView(ScrollView(this).apply { addView(list.view) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                height = (resources.displayMetrics.heightPixels * 0.45).toInt()
            })
            return
        }
        val space = snapshot.space(spaceId) ?: snapshot.spaceOrAll(null)
        val sites = snapshot.sitesOf(space)
        val head = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        val titles = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        titles.addView(TextView(this).apply {
            text = space?.name ?: getString(R.string.app_name)
            setTextColor(palette.text)
            textSize = 22f
            typeface = Typeface.DEFAULT_BOLD
        })
        titles.addView(TextView(this).apply {
            text = resources.getQuantityString(R.plurals.home_widget_sites, sites.size, sites.size)
            setTextColor(palette.subtext)
            textSize = 12f
        })
        head.addView(titles, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        body.addView(head)

        if (snapshot.spaces.size > 1) {
            val chips = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; setPadding(0, dp(10), 0, dp(4)) }
            for (s in snapshot.spaces) {
                val on = s.id == space?.id
                chips.addView(TextView(this).apply {
                    text = s.name
                    textSize = 12f
                    setTextColor(if (on) palette.onAccent else palette.text)
                    background = GradientDrawable().apply {
                        cornerRadius = dp(14).toFloat()
                        setColor(if (on) palette.accent else palette.field)
                    }
                    setPadding(dp(12), dp(5), dp(12), dp(5))
                    setOnClickListener {
                        spaceId = s.id
                        if (keepsPick && HomeWidgetProvider.isPlaced(this@WidgetFolderActivity, widgetId)) {
                            WidgetPrefs(this@WidgetFolderActivity, widgetId).space = s.id
                            HomeWidgetProvider.refresh(this@WidgetFolderActivity, widgetId)
                        }
                        draw()
                    }
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { marginEnd = dp(6) })
            }
            body.addView(HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false; addView(chips) })
        }

        if (sites.isEmpty()) {
            body.addView(TextView(this).apply {
                setText(R.string.home_widget_empty)
                setTextColor(palette.subtext)
                setPadding(0, dp(18), 0, dp(12))
            })
            return
        }
        val columns = 4
        val grid = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(0, dp(10), 0, 0) }
        for (rowStart in sites.indices step columns) {
            val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            for (i in rowStart until rowStart + columns) {
                val site = sites.getOrNull(i)
                row.addView(if (site == null) View(this) else cell(site), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            }
            grid.addView(row)
        }
        body.addView(ScrollView(this).apply { addView(grid) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            height = minOf(dp(96) * ((sites.size + columns - 1) / columns), (resources.displayMetrics.heightPixels * 0.55).toInt())
        })
    }

    private fun cell(site: WidgetSite) = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER_HORIZONTAL
        setPadding(dp(2), dp(8), dp(2), dp(8))
        contentDescription = site.name
        setOnClickListener {
            startActivity(WidgetIntents.link(this@WidgetFolderActivity, site.link))
            finish()
        }
        addView(ImageView(context).apply { setImageBitmap(SiteArt.well(context, site, dp(56), dark)) }, LinearLayout.LayoutParams(dp(56), dp(56)))
        addView(TextView(context).apply {
            text = site.name
            setTextColor(palette.text)
            textSize = 11.5f
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            gravity = Gravity.CENTER
            setPadding(0, dp(4), 0, 0)
        })
        if (site.running) {
            addView(View(context).apply {
                background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(palette.accent) }
            }, LinearLayout.LayoutParams(dp(5), dp(5)).apply { topMargin = dp(2) })
        }
    }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    companion object {
        /** How far the home screen behind the panel is dimmed. */
        const val DIM = 0.45f
    }
}
