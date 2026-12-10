import XCTest

final class PaperfolioWorkflowTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor private func launch(samples: Bool, arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["FLATLY_UI_TESTING"] = "1"
        if samples { app.launchEnvironment["FLATLY_DEMO_DATA"] = "1" }
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + arguments
        app.launch()
        return app
    }

    @MainActor private func capture(_ app: XCUIApplication, name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor func testResumeAdjustmentsPreserveDraftUntilSavedAndExportTheSavedPage() {
        let app = launch(samples: true)
        let resume = app.descendants(matching: .any).matching(identifier: "library.recentCard").firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 90))
        resume.tap()
        let off = app.buttons["adjustment.shadows.off"]
        let standard = app.buttons["adjustment.shadows.standard"]
        XCTAssertTrue(off.waitForExistence(timeout: 12))
        XCTAssertTrue(off.isSelected)
        let enhance = app.buttons["adjustment.enhance"]
        XCTAssertTrue(enhance.waitForExistence(timeout: 5))
        let initiallyEnhanced = enhance.isSelected
        let book = app.buttons["adjustment.book"]
        XCTAssertTrue(book.waitForExistence(timeout: 5))
        XCTAssertFalse(book.isSelected)
        book.tap()
        XCTAssertTrue(book.isSelected)
        enhance.tap()
        XCTAssertNotEqual(enhance.isSelected, initiallyEnhanced)
        standard.tap()
        XCTAssertTrue(standard.isSelected)
        XCTAssertNotEqual(enhance.isSelected, initiallyEnhanced)
        app.buttons["adjustment.reset"].tap()
        XCTAssertTrue(book.isSelected, "A colour reset must not undo page geometry.")
        XCTAssertTrue(off.isSelected)
        app.buttons["adjustment.compare.original"].tap()
        XCTAssertTrue(app.buttons["adjustment.compare.original"].isSelected)
        app.buttons["adjustment.cancel"].tap()
        let adjust = app.buttons["editor.adjustmentsButton"]
        XCTAssertTrue(adjust.waitForExistence(timeout: 8))
        adjust.tap()
        XCTAssertTrue(off.waitForExistence(timeout: 12))
        XCTAssertTrue(off.isSelected, "Cancelling must discard unsaved adjustments.")
        XCTAssertEqual(enhance.isSelected, initiallyEnhanced)
        XCTAssertFalse(book.isSelected, "Cancelling the draft must discard page flattening too.")
        standard.tap()
        let export = app.buttons["adjustment.export"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: export)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
        capture(app, name: "12-A-手动调整")
        export.tap()
        let confirmation = app.sheets["保存调整后导出整份文稿？"]
        let confirmExport = confirmation.buttons.matching(identifier: "adjustment.confirmExport").firstMatch
        XCTAssertTrue(confirmExport.waitForExistence(timeout: 8))
        confirmExport.tap()
        let pdf = app.buttons["export.format.pdf"]
        XCTAssertTrue(pdf.waitForExistence(timeout: 30))
        pdf.tap()
        reveal(app.switches["export.searchablePDF"], in: app)
        XCTAssertEqual(app.switches["export.searchablePDF"].value as? String, "0")
        capture(app, name: "13-A-导出格式")
        app.buttons["export.doneButton"].tap()
        app.buttons["adjustment.complete"].tap()
        XCTAssertTrue(adjust.waitForExistence(timeout: 10))
        adjust.tap()
        XCTAssertTrue(standard.waitForExistence(timeout: 10))
        XCTAssertTrue(standard.isSelected, "The share path must persist the edited page.")
    }

    @MainActor func testEnhanceAndSharpenSavesRefinementsAndAppliesOnlyToSelectedPages() {
        let app = launch(samples: true)
        func waitFor(_ element: XCUIElement, _ format: String, timeout: TimeInterval = 30,
                     file: StaticString = #filePath, line: UInt = #line) {
            let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)
            XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: timeout), .completed,
                           "Expected \(format) on \(element)", file: file, line: line)
        }
        let resume = app.descendants(matching: .any).matching(identifier: "library.recentCard").firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 90))
        resume.tap()
        let cancel = app.buttons["adjustment.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 15))
        cancel.tap()
        let filters = app.buttons["editor.filterButton"]
        XCTAssertTrue(filters.waitForExistence(timeout: 10))
        filters.tap()
        let sharpen = app.buttons["editor.filter.enhanceAndSharpen"]
        XCTAssertTrue(sharpen.waitForExistence(timeout: 10))
        XCTAssertTrue(sharpen.isHittable, "The detail preset should be visible without scrolling.")
        XCTAssertEqual(sharpen.label, "增强并锐化")
        XCTAssertTrue(app.buttons["editor.filter.original"].isSelected)
        sharpen.tap()
        waitFor(sharpen, "exists == true AND enabled == true AND selected == true")
        let choose = app.buttons["editor.applyFilterToSelectionButton"]
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["editor.applyFilterToAllButton"].exists)
        capture(app, name: "23-增强并锐化滤镜")

        // A second tap opens the same recipe for manual refinement.
        sharpen.tap()
        let detail = app.buttons["adjustment.enhanceAndSharpen"]
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertTrue(detail.isSelected)
        let auto = app.buttons["adjustment.enhance"]
        auto.tap()
        XCTAssertTrue(auto.isSelected)
        XCTAssertFalse(detail.isSelected)
        let pencil = app.buttons["adjustment.lightText"]
        pencil.tap()
        XCTAssertTrue(pencil.isSelected)
        XCTAssertFalse(auto.isSelected)
        detail.tap()
        XCTAssertTrue(detail.isSelected)
        XCTAssertFalse(pencil.isSelected)
        XCTAssertFalse(auto.isSelected)
        let light = app.buttons["adjustment.contrast.light"]
        reveal(light, in: app)
        light.tap()
        let complete = app.buttons["adjustment.complete"]
        waitFor(complete, "exists == true AND enabled == true")
        capture(app, name: "24-增强并锐化细调")
        complete.tap()
        waitFor(sharpen, "exists == true AND enabled == true AND selected == true")
        sharpen.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertTrue(detail.isSelected)
        XCTAssertTrue(light.isSelected, "The manual adjustment should survive reopening.")
        cancel.tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        choose.tap()
        let second = app.buttons["editor.filterSelection.page.2"]
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        let apply = app.buttons["editor.filterSelection.apply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["editor.filterSelection.page.1"].isEnabled)
        XCTAssertFalse(apply.isEnabled)
        let toggleAll = app.buttons["editor.filterSelection.toggleAll"]
        toggleAll.tap()
        XCTAssertTrue(apply.isEnabled)
        XCTAssertTrue(second.isSelected)
        toggleAll.tap()
        XCTAssertFalse(apply.isEnabled)
        second.tap()
        XCTAssertTrue(second.isSelected)
        XCTAssertTrue(apply.isEnabled)
        capture(app, name: "25-选择滤镜应用页")
        apply.tap()
        waitFor(apply, "exists == false")
        waitFor(sharpen, "exists == true AND enabled == true AND selected == true")
        let next = app.buttons["editor.nextPageButton"]
        next.tap()
        waitFor(sharpen, "exists == true AND enabled == true AND selected == true")
        XCTAssertTrue(app.buttons["editor.previousPageButton"].isEnabled)
        sharpen.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertTrue(detail.isSelected)
        XCTAssertTrue(app.buttons["adjustment.contrast.off"].isSelected,
                      "Copying a filter must not copy the source page's manual contrast.")
        cancel.tap()
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        next.tap()
        let original = app.buttons["editor.filter.original"]
        waitFor(original, "exists == true AND selected == true")
        XCTAssertFalse(sharpen.isSelected, "Unselected pages must retain their own filter.")
        let faint = app.buttons["editor.filter.lightText"]
        if !faint.isHittable { app.scrollViews["editor.filterStrip"].swipeLeft() }
        XCTAssertEqual(faint.label, "浅字增强")
        faint.tap()
        waitFor(faint, "exists == true AND enabled == true AND selected == true")
        capture(app, name: "26-浅字增强滤镜")
    }

    @MainActor func testDocumentExportsImagesOrImagePDFWithoutOptingIntoText() {
        let app = launch(samples: true)
        firstSampleCard(in: app).tap()
        app.buttons["document.exportImages"].tap()
        let jpg = app.buttons["export.format.jpg"]
        let png = app.buttons["export.format.png"]
        let pdf = app.buttons["export.format.pdf"]
        XCTAssertTrue(jpg.waitForExistence(timeout: 10))
        XCTAssertTrue(jpg.isSelected)
        png.tap()
        XCTAssertTrue(png.isSelected)
        XCTAssertFalse(app.switches["export.searchablePDF"].exists)
        XCTAssertFalse(app.buttons["export.advancedOptions"].exists)
        let compact = app.segmentedControls["export.pngResolution"].buttons["小文件"]
        reveal(compact, in: app)
        compact.tap()
        XCTAssertTrue(compact.isSelected)
        capture(app, name: "17-A-导出压缩选择")
        let action = app.buttons["export.actionButton"]
        XCTAssertEqual(action.label, "导出 PNG")
        action.tap()
        let size = app.staticTexts["export.resultSize"]
        XCTAssertTrue(size.waitForExistence(timeout: 30))
        XCTAssertFalse(size.label.isEmpty)
        XCTAssertTrue(app.staticTexts["export.resultBytes"].label.contains("字节"))
        XCTAssertTrue(app.buttons["export.saveButton"].exists)
        XCTAssertTrue(app.buttons["export.shareButton"].exists)
        let album = app.buttons["export.saveToPhotos"]
        XCTAssertTrue(album.waitForExistence(timeout: 8))
        capture(app, name: "18-A-导出实际大小")
        #if targetEnvironment(simulator)
        album.tap()
        let saved = app.descendants(matching: .any).matching(identifier: "export.saveToPhotos.saved").firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 35), "PhotoKit should finish the multi-page PNG transaction.")
        XCTAssertEqual(saved.value as? String, "4")
        XCTAssertTrue(saved.label.contains("4"), saved.label)
        capture(app, name: "29-图片保存到相册")
        #endif
        app.buttons["export.reviewBack"].tap()
        XCTAssertTrue(action.waitForExistence(timeout: 8))
        app.buttons["export.doneButton"].tap()
        app.buttons["document.exportButton"].tap()
        XCTAssertTrue(pdf.waitForExistence(timeout: 10))
        XCTAssertTrue(pdf.isSelected)
        let searchable = app.switches["export.searchablePDF"]
        // A Form can expose rows below the pinned export action before they are visible.
        // Scroll each row clear of both bars so the tap reaches the requested control.
        let form = app.collectionViews.firstMatch
        let navigation = app.navigationBars["导出文稿"]
        func visibleFormRow(_ row: XCUIElement, towardOptions: Bool) -> XCUIElement {
            for _ in 0..<6 {
                if row.exists {
                    let bounds = row.frame
                    if bounds.minY >= navigation.frame.maxY + 2,
                       bounds.maxY <= action.frame.minY - 2, row.isHittable {
                        return row
                    }
                    if bounds.minY < navigation.frame.maxY + 2 {
                        form.swipeDown()
                    } else {
                        form.swipeUp()
                    }
                } else if towardOptions {
                    form.swipeUp()
                } else {
                    form.swipeDown()
                }
            }
            XCTFail("The export form did not reveal \(row.debugDescription)")
            return row
        }
        func turnOnSearchablePDF() {
            let row = visibleFormRow(searchable, towardOptions: true)
            XCTAssertTrue(row.exists)
            XCTAssertEqual(row.value as? String, "0")
            let control = row.switches.firstMatch
            (control.exists && control.isHittable ? control : row).tap()
            XCTAssertEqual(row.value as? String, "1")
        }
        turnOnSearchablePDF()
        visibleFormRow(jpg, towardOptions: false).tap()
        XCTAssertTrue(jpg.isSelected)
        visibleFormRow(pdf, towardOptions: false).tap()
        XCTAssertTrue(pdf.isSelected)
        turnOnSearchablePDF()
        app.buttons["export.doneButton"].tap()
        app.buttons["document.exportButton"].tap()
        XCTAssertTrue(visibleFormRow(searchable, towardOptions: true).waitForExistence(timeout: 10))
        XCTAssertEqual(searchable.value as? String, "0")
    }

    @MainActor func testHomeAndBackup() {
        let app = launch(samples: false)
        XCTAssertTrue(app.buttons["library.scanButton"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["library.scanButton"].label, "扫描文稿")
        XCTAssertTrue(app.buttons["library.importMenu"].exists)
        XCTAssertTrue(app.buttons["library.empty.importPhotos"].exists)
        XCTAssertTrue(app.buttons["library.empty.importFiles"].exists)
        XCTAssertTrue(app.buttons["library.empty.pdfDesk"].exists)
        capture(app, name: "01-纸序首页")
        let backup = app.buttons["library.empty.backup"]
        reveal(backup, in: app)
        backup.tap()
        let automatic = app.switches["archive.iCloud"].firstMatch
        let wifi = app.switches["archive.iCloud.wifiOnly"].firstMatch
        func expectSwitch(_ row: XCUIElement, _ expected: String,
                          file: StaticString = #filePath, line: UInt = #line) {
            let ready = NSPredicate(format: "exists == true AND enabled == true AND value == %@", expected)
            expectUIState(row, ready, file: file, line: line)
        }
        func flip(_ row: XCUIElement) {
            let control = row.switches.firstMatch
            (control.exists && control.isHittable ? control : row).tap()
        }
        expectSwitch(automatic, "1")
        XCTAssertFalse(app.buttons["archive.connectCloud"].exists)
        expectSwitch(wifi, "1")
        capture(app, name: "02-备份恢复")
        flip(wifi)
        expectSwitch(wifi, "0")
        flip(automatic)
        expectSwitch(automatic, "0")
        expectUIState(wifi, NSPredicate(format: "exists == false"))
        let refresh = app.descendants(matching: .any).matching(identifier: "archive.iCloud.refresh").firstMatch
        XCTAssertTrue(refresh.waitForExistence(timeout: 8), "Turning off new backups must not hide history.")
        flip(automatic)
        expectSwitch(automatic, "1")
        expectSwitch(wifi, "0")
        reveal(app.buttons["archive.manual.create"], in: app)
        reveal(app.buttons["archive.manual.restore"], in: app)
        let advanced = app.buttons["archive.advanced"]
        reveal(advanced, in: app)
        advanced.tap()
        reveal(app.buttons["archive.connectCloud"], in: app)
        capture(app, name: "27-自选文件夹备份")
    }

    @MainActor func testBundledOpenSourceNoticesAreReadableWithoutOpeningGitHub() {
        let app = launch(samples: false)
        let settings = app.buttons["settings.button"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        XCTAssertTrue(element("settings.backup").waitForExistence(timeout: 10))
        let licenses = element("settings.licenses")
        reveal(licenses, in: app)
        licenses.tap()
        let source = element("licenses.source")
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        capture(app, name: "28-开源许可")
        let actionable = NSPredicate(format: "exists == true AND enabled == true AND hittable == true")
        let text = element("licenses.text")
        for key in ["thirdParty", "agpl", "pdf"] {
            let row = element("licenses." + key)
            expectUIState(row, actionable)
            // The detail title uses the same localized string as its NavigationLink.
            // Scope Back to this sheet's current detail, not the library below it.
            let title = row.label.isEmpty ? row.staticTexts.firstMatch.label : row.label
            XCTAssertFalse(title.isEmpty, "Missing localized title for \(key)")
            row.tap()
            XCTAssertTrue(text.waitForExistence(timeout: 10), "Missing bundled notice for \(key)")
            let back = app.navigationBars[title].buttons.firstMatch
            expectUIState(back, actionable)
            back.tap()
            expectUIState(text, NSPredicate(format: "exists == false"))
            expectUIState(row, actionable)
        }
    }

    @MainActor private func expectUIState(_ element: XCUIElement, _ predicate: NSPredicate,
                                          file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed,
                       "Expected \(predicate) on \(element)", file: file, line: line)
    }

    @MainActor private func firstSampleCard(in app: XCUIApplication) -> XCUIElement {
        let resume = app.descendants(matching: .any).matching(identifier: "library.recentCard").firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 90))
        let card = app.descendants(matching: .any).matching(identifier: "library.documentCard").firstMatch
        reveal(card, in: app)
        return card
    }

    @MainActor private func reveal(_ target: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 {
            if target.exists && target.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(target.isHittable, target.debugDescription)
    }

    @MainActor func testImportedLibraryOpensDeliveryOfficeAndStudio() {
        let app = launch(samples: true)
        let card = firstSampleCard(in: app)
        capture(app, name: "03-资料库")
        card.tap()
        XCTAssertTrue(app.buttons["workspace.studio"].waitForExistence(timeout: 12))
        capture(app, name: "04-文档详情")
        for (key, title, name) in [
            ("studio", "页面处理", "05-页面处理"), ("office", "Office 导出", "06-文字与表格"), ("delivery", "材料交付", "07-材料交付")
        ] {
            let button = app.buttons["workspace." + key]
            reveal(button, in: app)
            button.tap()
            let destination = app.navigationBars[title]
            XCTAssertTrue(destination.waitForExistence(timeout: 10), title)
            capture(app, name: name)
            destination.buttons.firstMatch.tap()
            XCTAssertTrue(button.waitForExistence(timeout: 10))
        }
    }

    @MainActor func testPageCanBeInspectedWhileReordering() {
        let app = launch(samples: true)
        firstSampleCard(in: app).tap()
        let more = app.buttons["document.moreMenu"]
        XCTAssertTrue(more.waitForExistence(timeout: 12))
        more.tap()
        let reorder = app.buttons["document.editPagesMenuItem"]
        XCTAssertTrue(reorder.waitForExistence(timeout: 10))
        reorder.tap()
        let row = app.buttons["document.pageRow.1"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let close = app.buttons["document.dismissReorderPreview"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        let image = app.descendants(matching: .any).matching(identifier: "editor.pageImage").firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        app.buttons["document.doneEditingButton"].tap()
        XCTAssertTrue(app.buttons["document.pageCard.1"].waitForExistence(timeout: 10))
    }

    @MainActor func testDetailShortcutsAtAccessibilityTextSize() {
        let app = launch(samples: true, arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let card = firstSampleCard(in: app)
        // A tall row can be only partly visible behind the floating scan bar.
        // Move its contents clear of both toolbars before opening the document.
        for _ in 0..<5 {
            let middle = card.frame.midY
            let height = app.frame.height
            if middle > height * 0.22 && middle < height * 0.74 { break }
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.54))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: middle >= height * 0.74 ? 0.31 : 0.77))
            from.press(forDuration: 0.08, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        expectUIState(card, NSPredicate(format: "exists == true AND hittable == true"))
        card.tap()
        XCTAssertTrue(app.buttons["document.moreMenu"].waitForExistence(timeout: 15), "Document detail did not open")
        let buttons = ["studio", "office", "delivery"].map { app.buttons["workspace." + $0] }
        var previous: CGRect?
        for button in buttons {
            XCTAssertTrue(button.waitForExistence(timeout: 15), "Missing detail shortcut \(button.identifier)")
            let frame = button.frame
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            XCTAssertGreaterThanOrEqual(frame.minX, app.frame.minX)
            XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX)
            if let previous {
                XCTAssertGreaterThanOrEqual(frame.minY, previous.maxY)
                XCTAssertEqual(frame.width, previous.width, accuracy: 1)
            }
            previous = frame
        }
        capture(app, name: "08-文档详情大字")
        reveal(buttons[2], in: app)
        buttons[2].tap()
        XCTAssertTrue(app.navigationBars["材料交付"].waitForExistence(timeout: 10))
    }

    @MainActor func testCardPairAndManualCollageCanExportOneSheet() {
        let app = launch(samples: true)
        _ = firstSampleCard(in: app)
        let sample = app.descendants(matching: .any).matching(identifier: "library.documentCard")
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Library card")).firstMatch
        reveal(sample, in: app)
        sample.tap()
        let entry = app.buttons["document.idCard"]
        XCTAssertTrue(entry.waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["document.collage"].exists)
        entry.tap()
        let card = app.buttons["collage.mode.idCard"]
        let generate = app.buttons["collage.generate"]
        let ready = NSPredicate(format: "exists == true AND enabled == true AND hittable == true")
        expectUIState(card, ready)
        expectUIState(generate, ready)
        XCTAssertTrue(card.isSelected)
        capture(app, name: "30-证件正反面拼图")
        let choose = app.buttons["collage.choose"]
        reveal(choose, in: app)
        choose.tap()
        let clear = app.buttons["collage.clearPages"]
        expectUIState(clear, ready)
        clear.tap()
        for number in [2, 1] {
            let image = app.buttons["collage.pick.\(number)"]
            expectUIState(image, ready)
            image.tap()
        }
        app.buttons["collage.applyPages"].tap()
        let swap = app.buttons["collage.swap"]
        XCTAssertTrue(swap.waitForExistence(timeout: 10))
        reveal(swap, in: app)
        swap.tap()
        for _ in 0..<4 { app.buttons["collage.rotate"].tap() }
        expectUIState(generate, ready)
        generate.tap()
        let photo = app.buttons["export.saveToPhotos"]
        XCTAssertTrue(photo.waitForExistence(timeout: 35))
        XCTAssertTrue(app.staticTexts["export.resultBytes"].label.contains("1 个文件"))
        capture(app, name: "31-证件拼图导出")
        #if targetEnvironment(simulator)
        photo.tap()
        let saved = app.descendants(matching: .any).matching(identifier: "export.saveToPhotos.saved").firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 30))
        XCTAssertEqual(saved.value as? String, "1")
        #endif
        app.buttons["export.reviewBack"].tap()
        for key in ["vertical", "horizontal", "grid", "freeform"] {
            let mode = app.buttons["collage.mode." + key]
            expectUIState(mode, ready)
            mode.tap()
            XCTAssertTrue(mode.isSelected)
        }
        capture(app, name: "32-手动自由拼图")
        let formats = app.segmentedControls["collage.format"]
        formats.buttons["PDF"].tap()
        expectUIState(generate, ready)
        generate.tap()
        XCTAssertTrue(app.staticTexts["export.resultSize"].waitForExistence(timeout: 35))
        XCTAssertFalse(photo.exists)
        XCTAssertTrue(app.buttons["export.saveButton"].exists)
    }

    @MainActor func testMarkupExportShowsFinalByteSizeBeforeOpeningFiles() {
        let app = launch(samples: true)
        firstSampleCard(in: app).tap()
        app.buttons["document.moreMenu"].tap()
        app.buttons["PDF 批注"].tap()
        let export = app.buttons["markup.export"]
        let enabled = NSPredicate(format: "exists == true AND enabled == true")
        let opened = XCTNSPredicateExpectation(predicate: enabled, object: export)
        XCTAssertEqual(XCTWaiter.wait(for: [opened], timeout: 30), .completed)
        export.tap()
        let selector = app.segmentedControls["markup.compression"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.buttons["屏幕优化"].tap()
        let save = app.buttons["markup.saveFile"]
        let ready = XCTNSPredicateExpectation(predicate: enabled, object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
        let size = app.descendants(matching: .any).matching(identifier: "markup.resultBytes").firstMatch
        XCTAssertTrue(size.exists)
        XCTAssertGreaterThan(Int(size.value as? String ?? "") ?? 0, 0)
        capture(app, name: "21-批注PDF压缩与实测大小")
    }

    @MainActor func testChineseCameraCaptureModeAndFirstPage() {
        let app = launch(samples: true, arguments: ["-reviewEdgesAfterScan", "NO", "-FLATLY_TEST_SLOW_SHUTTER"])
        _ = firstSampleCard(in: app)
        app.buttons["library.scanButton"].tap()
        let finder = app.descendants(matching: .any).matching(identifier: "camera.viewfinder").firstMatch
        XCTAssertTrue(finder.waitForExistence(timeout: 15))
        func chooseQuality(_ tier: String, _ dimension: String) {
            let option = app.buttons["camera.quality." + tier]
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
            XCTAssertTrue(option.isSelected)
            XCTAssertTrue((option.value as? String)?.contains(dimension) == true)
        }
        chooseQuality("compact", "1600")
        let mode = app.descendants(matching: .any).matching(identifier: "camera.auto").firstMatch
        XCTAssertEqual(mode.value as? String, "已关闭")
        let shutter = app.buttons["camera.shutter"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: shutter)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        shutter.tap()
        let thumbnail = app.buttons["camera.thumbnail"]
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 12))
        let firstPage = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "1"), object: thumbnail)
        XCTAssertEqual(XCTWaiter.wait(for: [firstPage], timeout: 10), .completed)
        let done = app.buttons["camera.done"]
        XCTAssertLessThan(app.buttons["camera.photos"].frame.midX, shutter.frame.midX)
        XCTAssertGreaterThan(thumbnail.frame.midX, shutter.frame.midX)
        XCTAssertGreaterThanOrEqual(mode.frame.height, 44)
        capture(app, name: "09-原生相机演示样张")
        chooseQuality("detailed", "4032")
        shutter.tap()
        // Press Done while the second photo is still being delivered.
        done.tap()
        let handle = app.descendants(matching: .any).matching(identifier: "corner.topLeft").firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 20))
        let initial = handle.value as? String
        XCTAssertNotNil(initial)
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 24, dy: 30)))
        let adjusted = handle.value as? String
        XCTAssertNotEqual(initial, adjusted)
        capture(app, name: "17-拍后逐页调整边界")
        app.buttons["scan.review.page.2"].tap()
        XCTAssertTrue(app.buttons["scan.review.page.2"].isSelected)
        XCTAssertTrue(handle.waitForExistence(timeout: 15))
        app.buttons["scan.review.previous"].tap()
        XCTAssertTrue(handle.waitForExistence(timeout: 15))
        XCTAssertEqual(handle.value as? String, adjusted)
        app.buttons["scan.review.back"].tap()
        XCTAssertTrue(done.waitForExistence(timeout: 15))
        done.tap()
        XCTAssertTrue(handle.waitForExistence(timeout: 15))
        XCTAssertEqual(handle.value as? String, adjusted, "继续拍摄应保留已经调整的四角。")
        let six = app.buttons["corner.sixPoints"]
        XCTAssertTrue(six.waitForExistence(timeout: 10))
        six.tap()
        func point(_ edge: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: "corner.extra." + edge + ".1").firstMatch
        }
        let upper = point("top")
        let left = point("left")
        let switchFold = app.buttons["corner.flipSpread"]
        XCTAssertTrue(switchFold.waitForExistence(timeout: 8))
        let verticalSeam = upper.exists
        XCTAssertTrue(verticalSeam || left.exists)
        switchFold.tap()
        XCTAssertTrue((verticalSeam ? left : upper).waitForExistence(timeout: 6))
        app.buttons["corner.fourCorners"].tap()
        app.buttons["corner.addPoint"].tap()
        let addTop = app.descendants(matching: .any).matching(identifier: "corner.segment.top.1").firstMatch
        XCTAssertTrue(addTop.waitForExistence(timeout: 6))
        addTop.tap()
        XCTAssertTrue(upper.waitForExistence(timeout: 6))
        app.buttons["corner.removePoint"].tap()
        expectUIState(upper, NSPredicate(format: "exists == false"))
        six.tap()
        XCTAssertTrue(switchFold.waitForExistence(timeout: 6))
        if !upper.exists { switchFold.tap() }
        XCTAssertTrue(upper.waitForExistence(timeout: 6))
        let tip = upper.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let before = upper.frame.midY
        tip.press(forDuration: 0.2, thenDragTo: tip.withOffset(CGVector(dx: 0, dy: 18)))
        XCTAssertGreaterThan(upper.frame.midY, before + 4)
        capture(app, name: "33-双页六点裁边")
        app.segmentedControls["scan.review.mode"].buttons["成品预览"].tap()
        let proof = app.descendants(matching: .any).matching(identifier: "scan.review.proof").firstMatch
        XCTAssertTrue(proof.waitForExistence(timeout: 20), "Unable to open folded spread preview. App state: \(app.state.rawValue)")
        XCTAssertGreaterThan(proof.frame.width, app.frame.width * 0.7)
        XCTAssertGreaterThan(proof.frame.height, app.frame.height * 0.35)
        capture(app, name: "18-扫描成品整页预览")
        app.buttons["scan.review.save"].tap()
        XCTAssertTrue(app.buttons["document.pageCard.2"].waitForExistence(timeout: 35))
        XCTAssertFalse(app.buttons["document.pageCard.3"].exists)
    }
}

extension PaperfolioWorkflowTests {

    @MainActor func testSystemScanReviewCanDiscardWithoutCreatingADocument() {
        let app = launch(samples: false, arguments: ["-cameraMode", "apple"])
        let empty = app.descendants(matching: .any).matching(identifier: "library.emptyState").firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 15))
        app.buttons["library.scanButton"].tap()
        let sample = app.buttons["scan.useSample"]
        XCTAssertTrue(sample.waitForExistence(timeout: 12))
        sample.tap()
        let handle = app.descendants(matching: .any).matching(identifier: "corner.topLeft").firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["scan.review.fullFrame"].isEnabled)
        let cancel = app.buttons["scan.review.cancel"]
        let confirmation = app.buttons["scan.discard.confirm"]
        cancel.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        app.buttons["scan.discard.continue"].tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: confirmation)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 8), .completed)
        XCTAssertTrue(handle.isHittable)
        cancel.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        confirmation.tap()
        XCTAssertTrue(empty.waitForExistence(timeout: 15), "Expected the empty library after discarding the scan. App state: \(app.state.rawValue)")
        capture(app, name: "22-放弃扫描后的资料库")
        XCTAssertFalse(handle.exists)
        XCTAssertTrue(app.buttons["library.scanButton"].isHittable)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "library.documentCard").firstMatch.exists)
    }

    @MainActor func testOptInAutomaticShutterTakesOneSteadyPageAndPreviewsBothOriginals() {
        let app = launch(samples: true)
        _ = firstSampleCard(in: app)
        let scanner = app.buttons["library.scanButton"]
        scanner.tap()
        let mode = app.descendants(matching: .any).matching(identifier: "camera.auto").firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 15))
        XCTAssertEqual(mode.value as? String, "已关闭")
        let viewfinder = app.descendants(matching: .any).matching(identifier: "camera.viewfinder").firstMatch
        let outlinesPage = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "已检测到文档"), object: viewfinder)
        XCTAssertEqual(XCTWaiter.wait(for: [outlinesPage], timeout: 15), .completed)
        let pages = app.buttons["camera.thumbnail"]
        func expectPageCount(_ count: Int, within timeout: Double, stays: Bool = false,
                             file: StaticString = #filePath, line: UInt = #line) {
            let expected = "\(count) 页"
            let predicate = NSPredicate(format: stays ? "value != %@" : "value == %@", expected)
            let observation = XCTNSPredicateExpectation(predicate: predicate, object: pages)
            observation.isInverted = stays
            let outcome = XCTWaiter.wait(for: [observation], timeout: timeout)
            if outcome != .completed {
                let hint = app.descendants(matching: .any).matching(identifier: "camera.hint").firstMatch
                XCTFail("预期\(stays ? "保持" : "达到") \(expected)，实际 \(pages.value ?? "未知")，开关 \(mode.value ?? "未知")，提示 \(hint.exists ? hint.label : "无")", file: file, line: line)
            }
        }
        expectPageCount(0, within: 5)
        expectPageCount(0, within: 2, stays: true)
        mode.tap()
        expectPageCount(1, within: 10)
        expectPageCount(1, within: 3, stays: true)
        app.buttons["camera.shutter"].tap()
        expectPageCount(2, within: 10)
        pages.tap()
        let last = app.descendants(matching: .any).matching(identifier: "camera.pages.image.2").firstMatch
        let first = app.descendants(matching: .any).matching(identifier: "camera.pages.image.1").firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 20))
        capture(app, name: "16-拍摄原图与逐页预览")
        XCTAssertGreaterThan(last.frame.width, app.frame.width * 0.7)
        XCTAssertGreaterThan(last.frame.height, app.frame.height * 0.35)
        app.buttons["camera.pages.select.1"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.swipeLeft()
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        app.buttons["camera.pages.keepScanning"].tap()
        app.buttons["camera.cancel"].tap()
        let discard = app.buttons["scan.discard.confirm"]
        XCTAssertTrue(discard.waitForExistence(timeout: 8))
        discard.tap()
        XCTAssertTrue(scanner.waitForExistence(timeout: 10))
        scanner.tap()
        XCTAssertTrue(mode.waitForExistence(timeout: 10))
        XCTAssertEqual(mode.value as? String, "已开启", "拍摄模式应在重开相机后保留。")
    }

    @MainActor func testOfficeDraftCanBeKeptDiscardedAndSaved() {
        let app = launch(samples: true)
        firstSampleCard(in: app).tap()
        let office = app.buttons["workspace.office"]
        reveal(office, in: app)
        office.tap()
        XCTAssertTrue(app.buttons["office.saveFile"].waitForExistence(timeout: 10))
        let review = app.buttons["office.review.1"]
        reveal(review, in: app)
        review.tap()
        let field = app.descendants(matching: .any).matching(identifier: "review.lineText").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let original = field.value as? String
        field.tap()
        field.typeText("R1")
        app.navigationBars.buttons["返回"].tap()
        let exitAlert = app.alerts["校对内容尚未保存"]
        XCTAssertTrue(exitAlert.waitForExistence(timeout: 8))
        exitAlert.buttons["继续校对"].tap()
        XCTAssertTrue((field.value as? String)?.contains("R1") == true)
        app.navigationBars.buttons["返回"].tap()
        XCTAssertTrue(exitAlert.waitForExistence(timeout: 8))
        exitAlert.buttons["放弃本页修改"].tap()
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        review.tap()
        XCTAssertEqual(field.value as? String, original)
        field.tap()
        field.typeText("R2")
        app.buttons["review.save"].tap()
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        review.tap()
        XCTAssertTrue((field.value as? String)?.contains("R2") == true)
        capture(app, name: "10-校对保存后重开")
    }

    @MainActor func testMaterialPDFGenerationOpensPreviewAndShareAction() {
        let app = launch(samples: true)
        firstSampleCard(in: app).tap()
        let delivery = app.buttons["workspace.delivery"]
        reveal(delivery, in: app)
        delivery.tap()
        let generate = app.buttons["delivery.generate"]
        XCTAssertTrue(generate.waitForExistence(timeout: 10))
        generate.tap()
        let share = app.buttons["delivery.share"]
        XCTAssertTrue(share.waitForExistence(timeout: 45))
        let preview = app.buttons["预览目录与页面"]
        reveal(preview, in: app)
        capture(app, name: "11-材料交付生成结果")
        preview.tap()
        XCTAssertTrue(app.navigationBars["交付预览"].waitForExistence(timeout: 10))
        app.buttons["完成"].tap()
        XCTAssertTrue(share.exists)
    }
}
