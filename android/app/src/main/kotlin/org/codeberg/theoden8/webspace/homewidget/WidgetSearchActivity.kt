package org.codeberg.theoden8.webspace.homewidget

import android.app.Activity
import android.content.ClipboardManager
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import org.codeberg.theoden8.webspace.R

/**
 * What a search widget opens (HSW-003): a panel over the home screen with a
 * field, the keyboard up, the user's sites that match what is typed, the
 * search it runs and an address it opens. A light screen of its own, not the
 * app, so it is up at once; the app opens only for what is picked. A tap
 * outside closes it. It keeps nothing of what was typed.
 */
class WidgetSearchActivity : Activity() {
    private lateinit var snapshot: HomeWidgetSnapshot
    private lateinit var palette: Palette
    private var dark = false
    private lateinit var field: EditText
    private lateinit var list: SearchList
    private lateinit var chips: LinearLayout

    override fun onCreate(savedInstanceState: Bundle?) {
        snapshot = HomeWidgetStore.read(this)
        val id = intent.getIntExtra(WidgetIntents.EXTRA_ID, 0)
        val prefs = WidgetPrefs(this, id)
        val look = WidgetLook.of(this, prefs.style, snapshot)
        palette = look.now
        dark = look.nightNow
        setTheme(if (look.nightNow) R.style.WidgetPanel_Dark else R.style.WidgetPanel)
        super.onCreate(savedInstanceState)
        list = SearchList(this, snapshot, palette, dark) { startActivity(it); finish() }
        list.search = snapshot.searchOf(prefs.searchSite)
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE or WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        if (SearchList.blocksCapture(this)) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        window.addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        window.setDimAmount(WidgetFolderActivity.DIM)

        val scrim = FrameLayout(this).apply { setOnClickListener { finish() } }
        ViewCompat.setOnApplyWindowInsetsListener(scrim) { v, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime())
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            WindowInsetsCompat.CONSUMED
        }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply { cornerRadius = dp(28).toFloat(); setColor(palette.surface) }
            setPadding(0, dp(4), 0, dp(10))
            isClickable = true
            elevation = dp(12).toFloat()
        }
        card.addView(fieldRow())
        chips = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; setPadding(dp(14), dp(2), dp(14), dp(6)) }
        card.addView(HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false; addView(chips) })
        card.addView(ScrollView(this).apply { addView(list.view) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        scrim.addView(card, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP).apply {
            setMargins(dp(8), dp(16), dp(8), dp(16))
        })
        setContentView(scrim)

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
                if (enter) list.enter()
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
            val on = s.siteId == list.search?.siteId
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
                    list.search = s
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

    private fun show() = list.show(field.text.toString())

    private fun icon(res: Int, tint: Int, label: Int, onTap: () -> Unit) = ImageView(this).apply {
        setImageResource(res)
        setColorFilter(tint)
        contentDescription = getString(label)
        setPadding(dp(10), dp(10), dp(10), dp(10))
        layoutParams = LinearLayout.LayoutParams(dp(44), dp(44))
        setOnClickListener { onTap() }
    }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()
}
