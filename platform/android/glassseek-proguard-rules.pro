# PDFBox's optional JPX image decoder is not packaged. PDFBox probes for it
# at runtime; GlassSeek extracts the existing text layer and does not decode
# JPX image-only pages. Keep shrinking and every other missing-class check.
-dontwarn com.gemalto.jp2.JP2Decoder
