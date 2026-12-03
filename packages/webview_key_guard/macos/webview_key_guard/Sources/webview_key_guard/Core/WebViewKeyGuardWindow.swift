import Cocoa

/// Use together with WebViewKeyGuardFlutterViewController and keyGuardHost(for:).
open class WebViewKeyGuardWindow: NSWindow {
  public let keyGuardConfiguration = WebViewKeyGuardConfiguration.shared
  private let commandScope = WebViewCommandScope()
  private var activeKeyDownEvents: [NSEvent] = []
  var configurationForTesting: WebViewKeyGuardConfiguration?

  private var activeConfiguration: WebViewKeyGuardConfiguration {
    configurationForTesting ?? keyGuardConfiguration
  }

  private static let shortcutModifiers: NSEvent.ModifierFlags = [
    .command, .control, .option, .function,
  ]

  public func keyGuardHost(for content: NSViewController) -> NSViewController {
    WebViewKeyGuardHost(content: content, scope: commandScope,
                        configuration: activeConfiguration)
  }

  open override func keyDown(with event: NSEvent) {
    activeKeyDownEvents.append(event)
    defer { activeKeyDownEvents.removeLast() }
    if activeConfiguration.enabled,
       event.type == .keyDown,
       event.modifierFlags.intersection(Self.shortcutModifiers).isEmpty,
       WebViewKeyFocus.source(from: firstResponder) != nil {
      // Unmodified (or Shift-only) keys already declined by a focused WKWebView
      // still get a chance at native window controls (e.g. Return / Shift+Escape
      // buttons), but must not enter AppKit's main-menu lookup where macOS
      // ignores `.function` (Globe) and falsely matches 🌐F / 🌐E / NSBeep().
      _ = performKeyEquivalent(with: event)
      return
    }
    super.keyDown(with: event)
  }

  open override func doCommand(by selector: Selector) {
    guard activeConfiguration.enabled,
          let event = activeKeyDownEvents.last ?? NSApp?.currentEvent, event.type == .keyDown,
          let source = WebViewKeyFocus.source(from: firstResponder) else {
      super.doCommand(by: selector)
      return
    }
    commandScope.perform(from: source, event: event) {
      super.doCommand(by: selector)
    }
  }

  // AppKit forwards unhandled keyDown: to `nextResponder` before calling
  // `noResponder(for:)`. If a consumer attaches an NSWindowController
  // (`window.nextResponder != nil`), AppKit invokes `noResponder(for:)` on that
  // window controller rather than on this window.
  open override func noResponder(for eventSelector: Selector) {
    if eventSelector == #selector(NSResponder.keyDown(with:)),
       activeConfiguration.enabled,
       let event = activeKeyDownEvents.last ?? NSApp?.currentEvent,
       event.type == .keyDown,
       WebViewKeyFocus.source(from: firstResponder) != nil {
      return
    }
    handleUnhandledResponder(for: eventSelector)
  }

  /// Called when `noResponder(for:)` is not suppressed by the guard and is about
  /// to fall through to `NSWindow.noResponder(for:)` (which calls `NSBeep()` for
  /// `keyDown:`). Subclasses and tests may override this to observe fallback
  /// without changing the guard policy.
  open func handleUnhandledResponder(for eventSelector: Selector) {
    super.noResponder(for: eventSelector)
  }
}

private final class WebViewKeyGuardHost: NSViewController {
  init(content: NSViewController, scope: WebViewCommandScope,
       configuration: WebViewKeyGuardConfiguration) {
    super.init(nibName: nil, bundle: nil)
    view = WebViewCommandBoundary(scope: scope, configuration: configuration)
    view.frame = content.view.frame
    addChild(content)
    content.view.frame = view.bounds
    content.view.autoresizingMask = [.width, .height]
    view.addSubview(content.view)
  }

  required init?(coder: NSCoder) { fatalError("Use init(content:scope:configuration:)") }
}
