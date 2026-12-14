package org.codeberg.theoden8.webspace.homewidget

import android.app.Activity
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.text.Editable
import android.text.SpannableString
import android.text.Spanned
import android.text.style.StyleSpan
import android.text.InputType
import android.text.TextUtils
import android.text.TextWatcher
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import org.codeberg.theoden8.webspace.R

/**
 * What a search widget opens (HSW-003): a field with the keyboard up, the
 * user's sites that match what is typed, the search it runs and an address
 * it opens. A light screen of its own, not the app, so it is up at once; the
 * app opens only for what is picked. It keeps nothing of what was typed.
 */
class WidgetSearchActivity : Activity() {
    private lateinit var snapshot: HomeWidgetSnapshot
    private lateinit var palette: Palette
    private var dark = false
    private lateinit var field: EditText
    private lateinit var results: LinearLayout
    private lateinit var chips: LinearLayout
    private var search: WidgetSearch? = null
    private var first: (() -> Unit)? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        snapshot = HomeWidgetStore.read(this)
        val id = intent.getIntExtra(WidgetIntents.EXTRA_ID, 0)
        val prefs = WidgetPrefs(this, id)
        val look = WidgetLook.of(this, prefs.style, snapshot)
        palette = look.now
        dark = look.nightNow
        setTheme(if (look.nightNow) android.R.style.Theme_DeviceDefault_NoActionBar else android.R.style.Theme_DeviceDefault_Light_NoActionBar)
        super.onCreate(savedInstanceState)
        search = snapshot.searchOf(prefs.searchSite)
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE or WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        if (blocksCapture()) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(palette.surface)
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { v, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime())
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            WindowInsetsCompat.CONSUMED
        }
        root.addView(fieldRow())
        chips = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; setPadding(dp(14), dp(2), dp(14), dp(6)) }
        root.addView(HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false; addView(chips) })
        results = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(ScrollView(this).apply { addView(results) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        setContentView(root)
        // The window has no decor view, so no insets controller, until it has content.
        WindowCompat.getInsetsController(window, window.decorView).apply {
            isAppearanceLightStatusBars = !look.nightNow
            isAppearanceLightNavigationBars = !look.nightNow
        }

        if (intent.getBooleanExtra(WidgetIntents.EXTRA_PASTE, false)) {
            // Read once the window has focus: Android 10 and later hand the
            // clipboard only to the app in the foreground with focus.
            field.post { pasteClipboard() }
        }
        drawChips()
        show()
        field.requestFocus()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            getSystemService(InputMethodManager::class.java)?.showSoftInput(field, InputMethodManager.SHOW_IMPLICIT)
        }
    }

    private fun pasteClipboard() {
        val clip = getSystemService(ClipboardManager::class.java)?.primaryClip ?: return
        if (clip.itemCount == 0) return
        val text = clip.getItemAt(0).coerceToText(this)?.toString()?.trim().orEmpty()
        if (text.isEmpty()) return
        field.setText(text)
        field.setSelection(text.length)
    }

    private fun fieldRow(): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = GradientDrawable().apply {
                cornerRadius = dp(26).toFloat()
                setColor(palette.field)
                setStroke(dp(2), palette.accent)
            }
            setPadding(dp(6), 0, dp(6), 0)
        }
        row.addView(icon(R.drawable.ic_widget_back, palette.subtext, R.string.home_widget_back) { finish() })
        field = EditText(this).apply {
            hint = getString(R.string.home_widget_search_hint)
            setHintTextColor(palette.subtext)
            setTextColor(palette.text)
            background = null
            setSingleLine()
            textSize = 16f
            imeOptions = EditorInfo.IME_ACTION_GO or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            setOnEditorActionListener { _, action, event ->
                val enter = action == EditorInfo.IME_ACTION_GO ||
                    (event?.keyCode == KeyEvent.KEYCODE_ENTER && event.action == KeyEvent.ACTION_DOWN)
                if (enter) first?.invoke()
                enter
            }
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
                override fun afterTextChanged(s: Editable?) = show()
            })
        }
        row.addView(field, LinearLayout.LayoutParams(0, dp(52), 1f))
        row.addView(icon(R.drawable.ic_widget_paste, palette.subtext, R.string.home_widget_paste) { pasteClipboard() })
        return LinearLayout(this).apply {
            setPadding(dp(12), dp(10), dp(12), dp(8))
            addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
    }

    private fun drawChips() {
        chips.removeAllViews()
        for (s in snapshot.searches) {
            val site = snapshot.site(s.siteId) ?: continue
            val on = s.siteId == search?.siteId
            val chip = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(5), dp(5), dp(12), dp(5))
                background = GradientDrawable().apply {
                    cornerRadius = dp(16).toFloat()
                    setColor(if (on) SiteArt.blend(palette.field, palette.accent, 0.3f) else palette.surface)
                    setStroke(dp(1), if (on) palette.accent else SiteArt.blend(palette.surface, palette.subtext, 0.35f))
                }
                setOnClickListener {
                    search = s
                    drawChips()
                    show()
                }
            }
            chip.addView(ImageView(this).apply { setImageBitmap(SiteArt.dot(context, site, dp(20))) }, LinearLayout.LayoutParams(dp(20), dp(20)))
            chip.addView(TextView(this).apply {
                text = site.name
                setTextColor(palette.text)
                textSize = 12.5f
                if (on) typeface = Typeface.DEFAULT_BOLD
                setPadding(dp(6), 0, 0, 0)
            })
            chips.addView(chip, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { marginEnd = dp(8) })
        }
    }

    private fun show() {
        results.removeAllViews()
        first = null
        val q = field.text.toString().trim()
        val matches = snapshot.matching(q)
        if (matches.isNotEmpty()) {
            section(if (q.isEmpty()) R.string.home_widget_your_sites else R.string.home_widget_matching_sites)
            for (site in matches.take(if (q.isEmpty()) 12 else 8)) {
                row(SiteArt.well(this, site, dp(36), dark), site.name, highlight = q,
                    sub = if (site.running) getString(R.string.home_widget_running, site.host) else site.host) {
                    go(WidgetIntents.link(this, site.link))
                }
            }
        }
        if (q.isEmpty()) return
        if (matches.isEmpty()) goSection(q)
        val s = search
        val searchSite = s?.let { snapshot.site(it.siteId) }
        section(R.string.home_widget_search_section)
        if (s != null && searchSite != null) {
            row(SiteArt.dot(this, searchSite, dp(36)), getString(R.string.home_widget_search_row, q),
                sub = getString(R.string.home_widget_in_site, searchSite.name)) {
                go(WidgetIntents.search(this, snapshot, q, s.siteId))
            }
        } else {
            note(R.string.home_widget_no_search)
        }
        if (matches.isNotEmpty()) goSection(q)
    }

    /** What was typed, handed to the app, which opens it if it is an
     * address and searches for it if not: the URL bar's rule, not ours. */
    private fun goSection(q: String) {
        section(R.string.home_widget_address_section)
        row(null, getString(R.string.home_widget_open_address, q),
            sub = getString(R.string.home_widget_open_address_sub)) {
            go(WidgetIntents.search(this, snapshot, q, null))
        }
    }

    private fun go(intent: Intent) {
        startActivity(intent)
        finish()
    }

    private fun section(text: Int) {
        results.addView(TextView(this).apply {
            setText(text)
            isAllCaps = true
            letterSpacing = 0.06f
            setTextColor(palette.subtext)
            textSize = 11f
            typeface = Typeface.DEFAULT_BOLD
            setPadding(dp(18), dp(14), dp(18), dp(6))
        })
    }

    private fun note(text: Int) {
        results.addView(TextView(this).apply {
            setText(text)
            setTextColor(palette.subtext)
            textSize = 13f
            setPadding(dp(18), dp(6), dp(18), dp(6))
        })
    }

    private fun row(art: android.graphics.Bitmap?, title: String, sub: String, highlight: String = "", onTap: () -> Unit) {
        val selected = first == null
        if (selected) first = onTap
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(18), dp(9), dp(18), dp(9))
            if (selected) setBackgroundColor(SiteArt.blend(palette.surface, palette.accent, 0.16f))
            isClickable = true
            setOnClickListener { onTap() }
            val tv = TypedValue()
            if (!selected && theme.resolveAttribute(android.R.attr.selectableItemBackground, tv, true)) {
                setBackgroundResource(tv.resourceId)
            }
        }
        row.addView(ImageView(this).apply {
            if (art != null) setImageBitmap(art) else {
                setImageResource(R.drawable.ic_widget_open)
                setColorFilter(palette.subtext)
                setPadding(dp(6), dp(6), dp(6), dp(6))
            }
        }, LinearLayout.LayoutParams(dp(36), dp(36)))
        val texts = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(12), 0, 0, 0) }
        texts.addView(TextView(this).apply {
            text = bold(title, highlight)
            setTextColor(palette.text)
            textSize = 14.5f
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        })
        texts.addView(TextView(this).apply {
            text = sub
            setTextColor(palette.subtext)
            textSize = 12f
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        })
        row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        if (selected) {
            row.addView(TextView(this).apply {
                setText(R.string.home_widget_enter)
                setTextColor(palette.accent)
                textSize = 11f
            })
        }
        results.addView(row)
    }

    private fun icon(res: Int, tint: Int, label: Int, onTap: () -> Unit) = ImageView(this).apply {
        setImageResource(res)
        setColorFilter(tint)
        contentDescription = getString(label)
        setPadding(dp(10), dp(10), dp(10), dp(10))
        layoutParams = LinearLayout.LayoutParams(dp(44), dp(44))
        setOnClickListener { onTap() }
    }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    /** The app-wide screenshot block covers this screen too (SCREENBLOCK-002). */
    private fun blocksCapture(): Boolean =
        getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .getBoolean("flutter.$SCREENSHOT_BLOCK_KEY", false)

    companion object {
        private const val SCREENSHOT_BLOCK_KEY = "blockScreenshots"
    }

    /** [text] with the first occurrence of [q] in bold. */
    private fun bold(text: String, q: String): CharSequence {
        if (q.isEmpty()) return text
        val at = text.lowercase().indexOf(q.lowercase())
        if (at < 0) return text
        return SpannableString(text).apply {
            setSpan(StyleSpan(Typeface.BOLD), at, at + q.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
    }
}
