import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "AppActions")

/// Answers the app actions that the server relays to the app (design/011,
/// Decision): windows, desktop widgets, palettes, the tutorial and layout
/// files. The CLI sends each one to the server, and the server sends it to
/// the connection that sent `app.serve` (`ModelConnection`).
///
/// Each action runs the code of the v1 verb of the same name in
/// `ControlHandler`, so the two ways in cannot disagree while `control.sock`
/// is still there.
@MainActor
final class AppActions {
    private let handler: ControlHandler

    init(handler: ControlHandler) {
        self.handler = handler
    }

    /// The response to one relayed request, with the request's id.
    func respond(to request: MactermProtocol.Request) async -> MactermProtocol.Response {
        typealias P = MactermProtocol
        switch request.m {
        case P.WindowList.name:
            return await run(P.WindowList.self, request, "window.list", { _ in ControlArgs() }) {
                try .init(windows: Self.required($0.windows).map(Self.window))
            }
        case P.WindowNew.name:
            return await run(P.WindowNew.self, request, "window.new", { _ in ControlArgs() }) { _ in .init() }
        case P.WindowFocus.name:
            return await run(P.WindowFocus.self, request, "window.focus", { Self.windowArgs($0.window) }) { _ in .init() }
        case P.WindowClose.name:
            return await run(P.WindowClose.self, request, "window.close", { Self.windowArgs($0.window) }) { _ in .init() }
        case P.WidgetList.name:
            return await run(P.WidgetList.self, request, "widget.list", { _ in ControlArgs() }) {
                try .init(widgets: Self.required($0.widgets).map(Self.widget))
            }
        case P.WidgetNew.name:
            return await run(P.WidgetNew.self, request, "widget.new", { args in
                var control = ControlArgs(name: args.name, run: args.run)
                control.size = args.size
                return control
            }) { try .init(widget: Self.oneWidget($0)) }
        case P.WidgetSet.name:
            return await run(P.WidgetSet.self, request, "widget.set", { args in
                var control = ControlArgs()
                control.widget = args.widget
                control.size = args.size
                return control
            }) { try .init(widget: Self.oneWidget($0)) }
        case P.WidgetEdit.name:
            return await run(P.WidgetEdit.self, request, "widget.edit", { args in
                var control = ControlArgs()
                control.widget = args.widget
                return control
            }) { try .init(widget: Self.oneWidget($0)) }
        case P.WidgetDone.name:
            return await run(P.WidgetDone.self, request, "widget.done", { _ in ControlArgs() }) { _ in .init() }
        case P.WidgetRemove.name:
            return await run(P.WidgetRemove.self, request, "widget.remove", { args in
                var control = ControlArgs(force: args.force)
                control.widget = args.widget
                return control
            }) { _ in .init() }
        case P.PaletteList.name:
            return await run(P.PaletteList.self, request, "palette.list", { _ in ControlArgs() }) {
                try .init(palettes: Self.required($0.palettes).map(Self.palette))
            }
        case P.TutorRender.name:
            return await run(P.TutorRender.self, request, "tutor.render", { ControlArgs(topic: $0.topic, styled: $0.styled) }) {
                let tutorial = try Self.required($0.tutorial)
                return .init(topic: tutorial.topic, text: tutorial.text)
            }
        case P.LayoutApply.name:
            return await run(P.LayoutApply.self, request, "layout.apply", { ControlArgs(project: $0.project, force: $0.force) }) { _ in .init() }
        case P.LayoutSave.name:
            return await run(P.LayoutSave.self, request, "layout.save", { ControlArgs(project: $0.project) }) { _ in .init() }
        default:
            return Self.failure(request.id, code: "unknown_method", message: "The app has no action \(request.m).")
        }
    }

    /// Decodes the arguments, runs the v1 verb `command`, and encodes its
    /// data as the method's result.
    private func run<M: ProtocolMethod>(
        _ method: M.Type,
        _ request: MactermProtocol.Request,
        _ command: String,
        _ args: (M.Args) -> ControlArgs,
        _ result: (ControlData) throws -> M.Result
    ) async -> MactermProtocol.Response {
        let decoded: M.Args
        do {
            decoded = try request.args(of: method)
        } catch {
            return Self.failure(request.id, code: "invalid_args", message: "The arguments do not decode.")
        }
        let response = await handler.handle(ControlRequest(command: command, args: args(decoded)))
        guard response.ok else {
            let error = response.error ?? ControlError(code: .internalError, message: "The action failed.")
            return Self.failure(request.id, code: Self.code(error.code), message: error.message, hint: error.action)
        }
        do {
            return MactermProtocol.Response(re: request.id, method: method, result: try result(response.data ?? ControlData()))
        } catch {
            logger.error("app action \(command, privacy: .public): the data has no result")
            return Self.failure(request.id, code: "unavailable", message: "The app gave no result.")
        }
    }

    private static func windowArgs(_ window: String?) -> ControlArgs {
        var control = ControlArgs()
        control.window = window
        return control
    }

    private struct MissingData: Error {}

    private static func required<T>(_ value: T?) throws -> T {
        guard let value else { throw MissingData() }
        return value
    }

    private static func oneWidget(_ data: ControlData) throws -> MactermProtocol.WidgetInfo {
        try widget(required(data.widgets?.first))
    }

    private static func failure(_ re: UInt64, code: String, message: String, hint: String? = nil) -> MactermProtocol.Response {
        MactermProtocol.Response(re: re, err: MactermProtocol.ErrorInfo(code: code, message: message, hint: hint))
    }

    /// The protocol's code for a v1 code. A code with no match is
    /// `refused`: the CLI shows the message either way.
    static func code(_ code: ControlErrorCode) -> String {
        switch code {
        case .starting: "starting"
        case .notFound: "not_found"
        case .busy: "busy"
        case .badRequest, .ambiguous: "invalid_args"
        case .denied: "forbidden"
        case .internalError: "unavailable"
        case .unknownCommand: "unknown_method"
        case .noSurface, .readOnly, .unsupportedVersion, .cancelled: "refused"
        }
    }

    private static func window(_ w: ControlWindowInfo) -> MactermProtocol.WindowInfo {
        .init(
            index: UInt32(w.index),
            id: w.id,
            projectId: w.projectID,
            project: w.project,
            focused: w.focused,
            sidebarWidth: w.sidebarWidth,
            tabId: w.tabID,
            mirrored: w.mirrored
        )
    }

    private static func widget(_ w: ControlWidgetInfo) -> MactermProtocol.WidgetInfo {
        .init(
            index: UInt32(w.index),
            id: w.id,
            name: w.name,
            session: w.session,
            size: w.size,
            columns: UInt32(w.columns),
            rows: UInt32(w.rows),
            editing: w.editing,
            x: w.x,
            y: w.y,
            command: w.command
        )
    }

    private static func palette(_ p: ControlPaletteInfo) -> MactermProtocol.PaletteInfo {
        .init(id: p.id, file: p.file, name: p.name, description: p.description, keybind: p.keybind, error: p.error)
    }
}
