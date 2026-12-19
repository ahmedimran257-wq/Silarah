package com.silarah.app

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.os.Bundle
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.print.pdf.PrintedPdfDocument
import android.text.Layout
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import java.io.FileOutputStream

// The system print spooler owns the output. No shared file or network renderer.
class FamilyPrint(private val context: Context, private val rows: List<String>) : PrintDocumentAdapter() {
    private lateinit var paper: PrintAttributes

    override fun onLayout(old: PrintAttributes?, new: PrintAttributes,
                          signal: CancellationSignal, callback: LayoutResultCallback, extras: Bundle?) {
        if (signal.isCanceled) return callback.onLayoutCancelled()
        paper = new
        callback.onLayoutFinished(PrintDocumentInfo.Builder("Silarah.pdf")
            .setContentType(PrintDocumentInfo.CONTENT_TYPE_DOCUMENT).setPageCount(1).build(), old != new)
    }

    override fun onWrite(pages: Array<out PageRange>, target: ParcelFileDescriptor,
                         signal: CancellationSignal, callback: WriteResultCallback) {
        if (signal.isCanceled) return callback.onWriteCancelled()
        if (pages.none { it.start <= 0 && it.end >= 0 }) return callback.onWriteFinished(emptyArray())
        try {
            val pdf = PrintedPdfDocument(context, paper)
            try {
                val page = pdf.startPage(0)
                try {
                    val rect = page.info.contentRect
                    draw(page.canvas, rect.width(), rect.height())
                } finally {
                    pdf.finishPage(page)
                }
                if (signal.isCanceled) return callback.onWriteCancelled()
                FileOutputStream(target.fileDescriptor).use { pdf.writeTo(it) }
            } finally {
                pdf.close()
            }
            if (signal.isCanceled) callback.onWriteCancelled()
            else callback.onWriteFinished(arrayOf(PageRange(0, 0)))
        } catch (_: Exception) {
            callback.onWriteFailed(null)
        }
    }

    private fun draw(canvas: Canvas, width: Int, height: Int) {
        // Use the translated heading to choose a common page edge. Keep each
        // paragraph's natural reading order, including Latin names in Urdu.
        val direction = TextDirectionHeuristics.FIRSTSTRONG_LTR
        val rtl = direction.isRtl(rows.first(), 0, rows.first().length)
        val parts = (listOf("S I L A R A H") + rows).mapIndexed { index, text ->
            val label = index % 2 == 0
            val style = TextPaint(TextPaint.ANTI_ALIAS_FLAG).apply {
                textSize = if (index == 1) 28f else if (label) 11f else 15f
                color = Color.parseColor(if (label) "#806433" else "#103A39")
                isFakeBoldText = label || index == 1
            }
            val line = text.replace(Regex("\\s+"), " ").trim()
            val align = if (direction.isRtl(line, 0, line.length) == rtl)
                Layout.Alignment.ALIGN_NORMAL else Layout.Alignment.ALIGN_OPPOSITE
            StaticLayout.Builder.obtain(line, 0, line.length, style, 475)
                .setTextDirection(direction).setAlignment(align).setIncludePad(true).build()
        }
        val full = parts.sumOf { it.height + 10 } + 52
        val zoom = minOf(width / 535f, height.toFloat() / full)
        canvas.scale(zoom, zoom)
        canvas.translate(30f, 24f)
        parts.forEachIndexed { i, layout ->
            canvas.save()
            layout.draw(canvas)
            canvas.restore()
            canvas.translate(0f, layout.height + if (i % 2 == 1) 17f else 3f)
        }
    }
}
