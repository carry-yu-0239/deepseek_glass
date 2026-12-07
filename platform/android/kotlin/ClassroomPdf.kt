package com.carryyu.glassseek.deepseek_glass

import android.content.Context
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.text.PDFTextStripper
import java.io.File
import java.io.IOException
import java.io.Writer

internal object ClassroomPdf {
    fun read(context: Context, file: File): String = pages(context, file).joinToString("\n")

    fun pages(context: Context, file: File): List<String> {
        if (!file.isFile || file.length() !in 1..(24L * 1024 * 1024)) throw IOException("PDF size")
        PDFBoxResourceLoader.init(context.applicationContext)
        val buffer = StringBuilder()
        var total = 0
        val writer = object : Writer() {
            override fun write(cbuf: CharArray, off: Int, len: Int) {
                if (total + len > 240_000) throw IOException("PDF text limit")
                total += len
                buffer.append(cbuf, off, len)
            }
            override fun flush() {}
            override fun close() {}
        }
        PDDocument.load(file, MemoryUsageSetting.setupMixed(8L * 1024 * 1024)).use { pdf ->
            if (pdf.numberOfPages > 300 || !pdf.currentAccessPermission.canExtractContent()) {
                throw IOException("PDF cannot be indexed")
            }
            val extractor = PDFTextStripper().apply { sortByPosition = true }
            return (1..pdf.numberOfPages).map { page ->
                buffer.setLength(0)
                extractor.startPage = page
                extractor.endPage = page
                extractor.writeText(pdf, writer)
                buffer.toString()
            }
        }
    }
}
