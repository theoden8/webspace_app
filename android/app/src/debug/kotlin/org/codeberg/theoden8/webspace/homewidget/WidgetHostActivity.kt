package org.codeberg.theoden8.webspace.homewidget

import android.app.Activity
import android.os.Bundle
import android.widget.FrameLayout

class WidgetHostActivity : Activity() {
    lateinit var root: FrameLayout

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        root = FrameLayout(this)
        setContentView(root)
    }
}
