package org.codeberg.theoden8.webspace.homewidget

// Mirrors LibraryLayout in lib/settings/library_layout.dart: Kotlin cannot call the Dart rule.
enum class WidgetLayout {
    auto,
    grid,

    list;

    val next: WidgetLayout get() = entries[(ordinal + 1) % entries.size]

    fun place(count: Int, room: WidgetRoom): WidgetPlacement = when (this) {
        auto -> packed(count, room)
        grid -> WidgetPlacement(WidgetForm.icons, room.gridColumns)
        list -> WidgetPlacement(WidgetForm.rows, 1)
    }

    private fun packed(count: Int, room: WidgetRoom): WidgetPlacement {
        fun across(columns: Int) = WidgetPlacement(if (columns <= room.rowColumns) WidgetForm.rows else WidgetForm.icons, columns)
        for (columns in 1 until room.mostColumns) {
            val placement = across(columns)
            val tall = when (placement.form) {
                WidgetForm.rows -> room.rowsTall
                WidgetForm.icons -> room.iconsTall
            }
            if (count <= columns * tall) return placement
        }
        return across(room.mostColumns)
    }
}

enum class WidgetForm { rows, icons }

data class WidgetPlacement(val form: WidgetForm, val columns: Int)

data class WidgetRoom(val gridColumns: Int, val rowColumns: Int, val mostColumns: Int, val rowsTall: Int, val iconsTall: Int) {
    init {
        require(rowColumns in 1..mostColumns && gridColumns in 1..mostColumns) { "a grid holds at least a column of rows, and Grid within its most" }
    }

    companion object {
        const val ICON_DP = 56
        const val ICON_TALL_DP = 62
        const val ROW_DP = 150
        const val ROW_TALL_DP = 52

        fun of(widthDp: Int, heightDp: Int): WidgetRoom {
            val icons = maxOf(1, widthDp / ICON_DP)
            return WidgetRoom(
                gridColumns = icons,
                rowColumns = maxOf(1, minOf(icons, widthDp / ROW_DP)),
                mostColumns = icons,
                rowsTall = maxOf(1, heightDp / ROW_TALL_DP),
                iconsTall = maxOf(1, heightDp / ICON_TALL_DP),
            )
        }
    }
}
