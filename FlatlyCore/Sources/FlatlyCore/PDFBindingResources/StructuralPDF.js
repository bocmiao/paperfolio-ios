/* Structural page assembly. The bundled pdf-lib version and its notices are alongside this file. */
(function () {
    "use strict";
    const { PDFArray, PDFDict, PDFDocument, PDFHexString, PDFName, PDFNull, PDFNumber,
            PDFObjectCopier, PDFPage, PDFString, degrees } = PDFLib;
    const name = PDFName.of;

    function text(value) {
        return value instanceof PDFName || value instanceof PDFString || value instanceof PDFHexString
            ? value.decodeText() : undefined;
    }

    // PDFs may store named destinations in the older catalog dictionary or a PDF name tree.
    function readNames(document) {
        const destinations = new Map();
        const legacy = document.catalog.lookupMaybe(name("Dests"), PDFDict);
        if (legacy) {
            for (const [key, value] of legacy.entries()) destinations.set(text(key), value);
        }
        const names = document.catalog.lookupMaybe(name("Names"), PDFDict);
        const root = names && names.lookupMaybe(name("Dests"), PDFDict);
        const pending = root ? [root] : [];
        const visited = new Set();
        while (pending.length) {
            const node = pending.pop();
            if (visited.has(node)) continue;
            visited.add(node);
            const pairs = node.lookupMaybe(name("Names"), PDFArray);
            if (pairs) {
                for (let i = 0; i + 1 < pairs.size(); i += 2) {
                    destinations.set(text(pairs.lookup(i)), pairs.get(i + 1));
                }
            }
            const kids = node.lookupMaybe(name("Kids"), PDFArray);
            if (kids) {
                for (let i = 0; i < kids.size(); ++i) {
                    const child = kids.lookup(i);
                    if (child instanceof PDFDict) pending.push(child);
                }
            }
        }
        return destinations;
    }

    // Use explicit page destinations in the merged file, where names from different inputs
    // could collide. Drop only links whose targets are absent from this selection.
    function resolveLinks(document, pages, selected) {
        let names;
        const selectedRefs = new Set(selected.map(index => pages[index].ref));
        for (const index of selected) {
            const annotations = pages[index].node.Annots();
            if (!annotations) continue;
            for (let k = annotations.size() - 1; k >= 0; --k) {
                const annotation = annotations.lookup(k);
                if (!(annotation instanceof PDFDict) || text(annotation.lookup(name("Subtype"))) !== "Link") continue;
                const action = annotation.lookupMaybe(name("A"), PDFDict);
                const goTo = action && text(action.lookup(name("S"))) === "GoTo";
                if (!goTo && !annotation.has(name("Dest"))) continue;
                let destination = (goTo ? action : annotation).lookup(name(goTo ? "D" : "Dest"));
                const key = text(destination);
                if (key !== undefined) {
                    if (!names) names = readNames(document);
                    destination = document.context.lookup(names.get(key));
                }
                if (destination instanceof PDFDict) destination = destination.lookup(name("D"));
                const target = destination instanceof PDFArray ? destination.get(0) : undefined;
                const ref = target instanceof PDFNumber ? pages[target.asNumber()]?.ref : target;
                if (!selectedRefs.has(ref)) {
                    annotations.remove(k);
                    continue;
                }
                const explicit = destination.clone(document.context);
                explicit.set(0, ref);
                if (goTo) {
                    // A shared action may be used by more than one annotation.
                    const copy = action.clone(document.context);
                    copy.set(name("D"), explicit);
                    annotation.set(name("A"), copy);
                } else {
                    annotation.set(name("Dest"), explicit);
                }
            }
        }
    }

    async function append(result, meta, bytes) {
        const input = await PDFDocument.load(bytes, { parseSpeed: Infinity, updateMetadata: false });
        const pages = input.getPages();
        const selected = meta.indices;
        if (!Array.isArray(selected) || !selected.length ||
            !selected.every(i => Number.isInteger(i) && i >= 0 && i < pages.length) ||
            new Set(selected).size !== selected.length || !Number.isInteger(meta.rotation) || meta.rotation % 90) {
            throw new Error("Invalid PDF page selection or rotation");
        }
        resolveLinks(input, pages, selected);

        // Reserve each destination page's *actual* indirect reference before traversing any
        // contents, annotations or form resources. Back-references and GoTo targets thus point
        // to the visible output page. A reference to an omitted page cannot import its contents.
        const copier = PDFObjectCopier.for(input.context, result.context);
        for (const page of pages) input.context.assign(page.ref, PDFNull);
        const outputRefs = selected.map(index => copier.copy(pages[index].ref));
        for (let i = 0; i < selected.length; ++i) {
            const node = copier.copy(pages[selected[i]].node);
            const ref = outputRefs[i];
            result.context.assign(ref, node);
            const page = PDFPage.of(node, ref, result);
            const angle = (page.getRotation().angle + meta.rotation) % 360;
            page.setRotation(degrees((angle + 360) % 360));
            result.addPage(page);
        }
    }

    globalThis.PaperfolioPDF = {
        async create(title) {
            const pdf = await PDFDocument.create({ updateMetadata: false });
            if (title) pdf.setTitle(title);
            return pdf;
        },
        append,
        finish(pdf) {
            return pdf.save({ objectsPerTick: Infinity, updateFieldAppearances: false });
        }
    };
})();
