# Changelog

## 1.2
- New: PDFs bring all their pages. Pick one page or all of them; **Join pages** prints them as one continuous strip with no gaps; **Separate pages** turns each page into its own item.
- New: a **Size** menu (Fit paper, 2 to 4 strips, True size) replaces Split. True size prints a PDF at its real size, with as many strips as it needs.
- Better: Trim turns on when you add a PDF, so page margins don't shrink everything. PDFs are drawn sharper.

## 1.1
- New: **Split** prints a picture wider than the paper (a shipping label, say) as 2 to 4 strips side by side. Each strip has cut marks on its joining edges and dots for its order. Split prints use sharp black and white instead of dithering, for barcodes.
- New: the print size in millimetres is shown under the options.
- Better: **Trim white edges** reads the background colour from the picture's edge, so off-white paper, grey backgrounds and scans trim too. Stray specks and single transparent pixels no longer stop it. If the edge isn't one even colour (most photos), it still trims only white and transparent.
- Fix: builds with older Swift compilers (the v1.0 tag didn't).

## 1.0
First public release.

Protocol note for PeriPage A6, firmware V1.11: the "everything" information query (10 FF 70 F1) makes the next print start about 5 mm too far right, until something has been printed. Found with blind tests on paper. The separate firmware (10 FF 20 F1) and battery (10 FF 50 F1) queries don't. Earlier tests that blamed joins between rasters were unreliable for this reason, so whether joins matter is not known.

Connection note: on macOS, reopening a channel right after closing it, or about 2 seconds later while the idle link is dropped, gets no answer. The app closes the whole link and waits for the disconnect notification, and reuses an open link for 30 seconds.

Paper: status query 10 FF 40 answered 00 with paper, and 04 (once 06) without. The app treats the 04 flag as out of paper; the 02 flag is unknown. Printing without paper gives no error otherwise.
