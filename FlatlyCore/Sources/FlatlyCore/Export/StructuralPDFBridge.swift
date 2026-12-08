import Foundation
import JavaScriptCore

/// Executes bundled scripts in a new JavaScriptCore VM for each binding job.
/// The runtime has no DOM, file access, or network callbacks.
enum StructuralPDFBridge {
    struct Source {
        let url: URL
        let indices: [Int]
        let rotation: Int
    }

    private struct Selection: Encodable {
        let indices: [Int]
        let rotation: Int
    }

    static func write(sources: [Source], title: String, to output: URL,
                      libraryURL: URL, scriptURL: URL) throws {
        guard let context = JSGlobalContextCreate(nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { JSGlobalContextRelease(context) }
        let js = Runtime(context: context)
        try js.evaluate(String(contentsOf: libraryURL, encoding: .utf8))
        try js.evaluate(String(contentsOf: scriptURL, encoding: .utf8))
        try js.evaluate("""
            var jobResult, jobReady, jobDocument;
            function settle(promise) {
              jobReady = false;
              jobResult = undefined;
              Promise.resolve(promise).then(
                value => { jobResult = value; jobReady = true; },
                () => { jobReady = false; }
              );
            }
            """)
        try js.setJSON(title)
        try js.complete("PaperfolioPDF.create(jobOptions)")
        try js.evaluate("jobDocument = jobResult")
        for source in sources {
            try Task.checkCancellation()
            try js.setJSON(Selection(indices: source.indices, rotation: source.rotation))
            try js.loadBytes(from: source.url)
            try js.complete("PaperfolioPDF.append(jobDocument, jobOptions, jobInput)")
            try js.evaluate("jobInput = undefined; jobOptions = undefined")
        }
        try Task.checkCancellation()
        try js.complete("PaperfolioPDF.finish(jobDocument)")
        try js.writeResult(to: output)
    }

    private struct Runtime {
        let context: JSGlobalContextRef

        @discardableResult
        func evaluate(_ source: String) throws -> JSValueRef {
            let script = JSStringCreateWithUTF8CString(source)
            defer { JSStringRelease(script) }
            var exception: JSValueRef?
            guard let value = JSEvaluateScript(context, script, nil, nil, 1, &exception),
                  exception == nil else { throw CocoaError(.fileReadCorruptFile) }
            return value
        }

        func complete(_ expression: String) throws {
            // These promises use only in-memory JS operations. JavaScriptCore drains their
            // microtasks as the outermost JSEvaluateScript call returns.
            try evaluate("settle(" + expression + ")")
            guard JSValueToBoolean(context, try evaluate("jobReady")) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }

        func setJSON<T: Encodable>(_ options: T) throws {
            let data = try JSONEncoder().encode(options)
            let json = JSStringCreateWithUTF8CString(String(decoding: data, as: UTF8.self))
            defer { JSStringRelease(json) }
            guard let value = JSValueMakeFromJSONString(context, json) else { throw CocoaError(.fileReadCorruptFile) }
            JSValueProtect(context, value)
            defer { JSValueUnprotect(context, value) }
            let name = JSStringCreateWithUTF8CString("jobOptions")
            defer { JSStringRelease(name) }
            var exception: JSValueRef?
            JSObjectSetProperty(context, JSContextGetGlobalObject(context), name, value, 0, &exception)
            guard exception == nil else { throw CocoaError(.fileReadCorruptFile) }
        }

        func loadBytes(from url: URL) throws {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            let value = try evaluate("var jobInput; jobInput = new Uint8Array(" + String(data.count) + ")")
            guard let array = JSValueToObject(context, value, nil),
                  let bytes = JSObjectGetTypedArrayBytesPtr(context, array, nil) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
        }

        func writeResult(to url: URL) throws {
            let value = try evaluate("jobResult")
            guard JSValueGetTypedArrayType(context, value, nil) == kJSTypedArrayTypeUint8Array,
                  let array = JSValueToObject(context, value, nil),
                  let buffer = JSObjectGetTypedArrayBuffer(context, array, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let offset = JSObjectGetTypedArrayByteOffset(context, array, nil)
            let count = JSObjectGetTypedArrayByteLength(context, array, nil)
            let capacity = JSObjectGetArrayBufferByteLength(context, buffer, nil)
            guard count > 0, count <= capacity, offset <= capacity - count,
                  let bytes = JSObjectGetArrayBufferBytesPtr(context, buffer, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            // The global jobResult keeps the array alive. Consume its bytes synchronously
            // without calling back into JavaScriptCore while Foundation writes them.
            try Data(bytesNoCopy: bytes.advanced(by: offset), count: count, deallocator: .none)
                .write(to: url, options: .atomic)
        }
    }
}
