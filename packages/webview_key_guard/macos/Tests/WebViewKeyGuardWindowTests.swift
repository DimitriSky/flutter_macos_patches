import Cocoa
import WebKit
import XCTest
@testable import WebViewKeyGuardCore

final class WebViewKeyGuardWindowTests: XCTestCase {
  // Models real WebKit pass-2 redispatch after doneWithKeyEvent(false): WebKit
  // refuses to re-consume its own redispatched event in performKeyEquivalent(with:).
  private final class RedispatchedWebView: WKWebView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
  }

  private final class TestWindow: WebViewKeyGuardWindow {
    var noResponderSelectors: [Selector] = []
    var unhandledSelectors: [Selector] = []

    override func noResponder(for eventSelector: Selector) {
      noResponderSelectors.append(eventSelector)
      super.noResponder(for: eventSelector)
    }

    override func handleUnhandledResponder(for eventSelector: Selector) {
      unhandledSelectors.append(eventSelector)
    }
  }

  private final class AcceptingView: NSView {
    override var acceptsFirstResponder: Bool { true }
  }

  private final class AcceptingResponder: NSResponder {
    override var acceptsFirstResponder: Bool { true }
  }

  private final class ActionTarget: NSObject {
    var calls = 0
    var onAction: (() -> Void)?

    @objc func trigger(_ sender: Any?) {
      calls += 1
      onAction?()
    }
  }

  private func configuration() -> WebViewKeyGuardConfiguration {
    let name = "WebViewKeyGuardWindowTests.\(UUID())"
    let defaults = UserDefaults(suiteName: name)!
    addTeardownBlock { defaults.removePersistentDomain(forName: name) }
    return WebViewKeyGuardConfiguration(defaults: defaults)
  }

  private func makeWindow(
    configuration: WebViewKeyGuardConfiguration,
    extraSubviews: [NSView] = []
  ) -> (window: TestWindow, webView: WKWebView) {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    let window = TestWindow(
      contentRect: frame,
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false
    )
    window.configurationForTesting = configuration

    let webView = RedispatchedWebView(frame: frame)
    let content = NSViewController()
    content.view = NSView(frame: frame)
    content.view.addSubview(webView)
    for subview in extraSubviews {
      content.view.addSubview(subview)
    }
    window.contentViewController = window.keyGuardHost(for: content)
    return (window, webView)
  }

  private func keyEvent(
    _ code: UInt16,
    characters: String,
    modifiers: NSEvent.ModifierFlags = [],
    type: NSEvent.EventType = .keyDown
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: type,
      location: .zero,
      modifierFlags: modifiers,
      timestamp: 10,
      windowNumber: 0,
      context: nil,
      characters: characters,
      charactersIgnoringModifiers: characters,
      isARepeat: false,
      keyCode: code
    )!
  }

  func testFocusedWebViewSilencesUnhandledKeyDownAcrossKeyCategoriesAndModifiers() {
    let (window, webView) = makeWindow(configuration: configuration())
    XCTAssertTrue(window.makeFirstResponder(webView))
    XCTAssertNil(NSApp?.currentEvent)

    let unmodifiedEvents: [NSEvent] = [
      keyEvent(123, characters: "\u{f702}"), // ArrowLeft
      keyEvent(124, characters: "\u{f703}"), // ArrowRight
      keyEvent(125, characters: "\u{f701}"), // ArrowDown
      keyEvent(126, characters: "\u{f700}"), // ArrowUp
      keyEvent(40, characters: "k"),
      keyEvent(3, characters: "f"),
      keyEvent(14, characters: "e"),
      keyEvent(49, characters: " "),
      keyEvent(48, characters: "\t"),
      keyEvent(36, characters: "\r"),
      keyEvent(53, characters: "\u{1b}"),
      keyEvent(53, characters: "\u{1b}", modifiers: .shift),
      keyEvent(3, characters: "F", modifiers: .shift),
    ]

    for event in unmodifiedEvents {
      window.keyDown(with: event)
    }

    XCTAssertTrue(window.noResponderSelectors.isEmpty)
    XCTAssertTrue(window.unhandledSelectors.isEmpty)

    let modifiedEvents: [NSEvent] = [
      keyEvent(123, characters: "\u{f702}", modifiers: [.numericPad, .function]),
      keyEvent(124, characters: "\u{f703}", modifiers: [.numericPad, .function]),
      keyEvent(36, characters: "\r", modifiers: .command),
      keyEvent(40, characters: "k", modifiers: .command),
      keyEvent(8, characters: "c", modifiers: .control),
      keyEvent(124, characters: "\u{f703}", modifiers: .option),
    ]

    for event in modifiedEvents {
      window.keyDown(with: event)
    }

    XCTAssertEqual(
      window.noResponderSelectors,
      Array(repeating: #selector(NSResponder.keyDown(with:)), count: modifiedEvents.count)
    )
    XCTAssertTrue(window.unhandledSelectors.isEmpty)
  }

  func testFocusedWebViewReachedThroughIntermediateResponderSilencesUnhandledKeyDown() {
    let (window, webView) = makeWindow(configuration: configuration())
    let responder = AcceptingResponder()
    let intermediate = NSResponder()
    responder.nextResponder = intermediate
    intermediate.nextResponder = webView
    defer {
      responder.nextResponder = nil
      intermediate.nextResponder = nil
    }

    XCTAssertTrue(window.makeFirstResponder(responder))
    window.keyDown(with: keyEvent(40, characters: "k"))
    XCTAssertTrue(window.noResponderSelectors.isEmpty)
    XCTAssertTrue(window.unhandledSelectors.isEmpty)

    window.keyDown(with: keyEvent(40, characters: "k", modifiers: .command))
    XCTAssertEqual(window.noResponderSelectors, [#selector(NSResponder.keyDown(with:))])
    XCTAssertTrue(window.unhandledSelectors.isEmpty)
  }

  func testDisabledGuardAndNonWebViewFocusStillForwardUnhandledKeyDown() {
    let config = configuration()
    let otherView = AcceptingView(frame: NSRect(x: 0, y: 0, width: 40, height: 20))
    let (window, webView) = makeWindow(configuration: config, extraSubviews: [otherView])
    let arrowRight = keyEvent(124, characters: "\u{f703}")
    let hardwareArrowRight = keyEvent(124, characters: "\u{f703}", modifiers: [.numericPad, .function])

    XCTAssertTrue(window.makeFirstResponder(webView))
    config.setEnabled(false)
    window.keyDown(with: arrowRight)
    XCTAssertEqual(window.noResponderSelectors, [#selector(NSResponder.keyDown(with:))])
    XCTAssertEqual(window.unhandledSelectors, [#selector(NSResponder.keyDown(with:))])

    window.noResponderSelectors.removeAll()
    window.unhandledSelectors.removeAll()
    config.setEnabled(true)
    window.keyDown(with: arrowRight)
    XCTAssertTrue(window.noResponderSelectors.isEmpty)
    XCTAssertTrue(window.unhandledSelectors.isEmpty)

    window.keyDown(with: hardwareArrowRight)
    XCTAssertEqual(window.noResponderSelectors, [#selector(NSResponder.keyDown(with:))])
    XCTAssertTrue(window.unhandledSelectors.isEmpty)

    window.noResponderSelectors.removeAll()
    XCTAssertTrue(window.makeFirstResponder(otherView))
    window.keyDown(with: arrowRight)
    XCTAssertEqual(window.noResponderSelectors, [#selector(NSResponder.keyDown(with:))])
    XCTAssertEqual(window.unhandledSelectors, [#selector(NSResponder.keyDown(with:))])

    window.noResponderSelectors.removeAll()
    window.unhandledSelectors.removeAll()
    XCTAssertTrue(window.makeFirstResponder(nil))
    window.keyDown(with: arrowRight)
    XCTAssertEqual(window.noResponderSelectors, [#selector(NSResponder.keyDown(with:))])
    XCTAssertEqual(window.unhandledSelectors, [#selector(NSResponder.keyDown(with:))])
  }

  func testNonKeyDownSelectorsAndDirectCallWithoutActiveEventStillForward() {
    let (window, webView) = makeWindow(configuration: configuration())
    XCTAssertTrue(window.makeFirstResponder(webView))
    XCTAssertNil(NSApp?.currentEvent)

    window.noResponder(for: #selector(NSResponder.keyUp(with:)))
    window.noResponder(for: #selector(NSResponder.mouseDown(with:)))
    window.noResponder(for: #selector(NSResponder.keyDown(with:)))

    XCTAssertEqual(window.unhandledSelectors, [
      #selector(NSResponder.keyUp(with:)),
      #selector(NSResponder.mouseDown(with:)),
      #selector(NSResponder.keyDown(with:)),
    ])
  }

  func testSiblingNativeButtonKeyEquivalentsStillFireThroughWindowKeyDown() {
    let returnTarget = ActionTarget()
    let returnButton = NSButton(
      title: "OK",
      target: returnTarget,
      action: #selector(ActionTarget.trigger(_:))
    )
    returnButton.keyEquivalent = "\r"

    let cancelTarget = ActionTarget()
    let cancelButton = NSButton(
      title: "Cancel",
      target: cancelTarget,
      action: #selector(ActionTarget.trigger(_:))
    )
    cancelButton.keyEquivalent = "\u{1b}"
    cancelButton.keyEquivalentModifierMask = .shift

    let (window, webView) = makeWindow(
      configuration: configuration(),
      extraSubviews: [returnButton, cancelButton]
    )
    XCTAssertTrue(window.makeFirstResponder(webView))

    window.keyDown(with: keyEvent(36, characters: "\r"))
    window.keyDown(with: keyEvent(53, characters: "\u{1b}", modifiers: .shift))
    window.keyDown(with: keyEvent(124, characters: "\u{f703}"))
    window.keyDown(with: keyEvent(124, characters: "\u{f703}", modifiers: [.numericPad, .function]))

    XCTAssertEqual(returnTarget.calls, 1)
    XCTAssertEqual(cancelTarget.calls, 1)
    XCTAssertEqual(window.noResponderSelectors, [#selector(NSResponder.keyDown(with:))])
    XCTAssertTrue(window.unhandledSelectors.isEmpty)
  }

  func testNestedKeyDownBalancesActiveEventStack() {
    let target = ActionTarget()
    let button = NSButton(
      title: "OK",
      target: target,
      action: #selector(ActionTarget.trigger(_:))
    )
    button.keyEquivalent = "\r"

    let (window, webView) = makeWindow(
      configuration: configuration(),
      extraSubviews: [button]
    )
    target.onAction = { [weak window] in
      window?.keyDown(with: self.keyEvent(124, characters: "\u{f703}", modifiers: [.numericPad, .function]))
    }
    XCTAssertTrue(window.makeFirstResponder(webView))

    window.keyDown(with: keyEvent(36, characters: "\r"))
    XCTAssertEqual(target.calls, 1)
    XCTAssertEqual(window.noResponderSelectors, [#selector(NSResponder.keyDown(with:))])
    XCTAssertTrue(window.unhandledSelectors.isEmpty)

    // Stack must be empty after both nested keyDown calls unwind.
    XCTAssertNil(NSApp?.currentEvent)
    window.noResponder(for: #selector(NSResponder.keyDown(with:)))
    XCTAssertEqual(window.unhandledSelectors, [#selector(NSResponder.keyDown(with:))])
  }

  func testPlainAndShiftedWebViewKeysDoNotTriggerGlobeMenuItemsOrBeep() {
    let config = configuration()
    let otherView = AcceptingView(frame: NSRect(x: 0, y: 0, width: 40, height: 20))
    let (window, webView) = makeWindow(configuration: config, extraSubviews: [otherView])

    let fullScreenTarget = ActionTarget()
    let emojiTarget = ActionTarget()

    let previousMenu = NSApp.mainMenu
    defer { NSApp.mainMenu = previousMenu }

    let mainMenu = NSMenu(title: "Main Menu")
    let viewMenuItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
    let viewMenu = NSMenu(title: "View")
    let fullScreenItem = NSMenuItem(
      title: "Enter Full Screen",
      action: #selector(ActionTarget.trigger(_:)),
      keyEquivalent: "f"
    )
    fullScreenItem.target = fullScreenTarget
    fullScreenItem.keyEquivalentModifierMask = [.function]
    viewMenu.addItem(fullScreenItem)
    viewMenuItem.submenu = viewMenu
    mainMenu.addItem(viewMenuItem)

    let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    let editMenu = NSMenu(title: "Edit")
    let emojiItem = NSMenuItem(
      title: "Emoji & Symbols",
      action: #selector(ActionTarget.trigger(_:)),
      keyEquivalent: "e"
    )
    emojiItem.target = emojiTarget
    emojiItem.keyEquivalentModifierMask = [.function]
    editMenu.addItem(emojiItem)
    editMenuItem.submenu = editMenu
    mainMenu.addItem(editMenuItem)

    NSApp.mainMenu = mainMenu
    XCTAssertTrue(window.makeFirstResponder(webView))

    window.keyDown(with: keyEvent(3, characters: "f"))
    window.keyDown(with: keyEvent(3, characters: "F", modifiers: .shift))
    window.keyDown(with: keyEvent(14, characters: "e"))
    window.keyDown(with: keyEvent(14, characters: "E", modifiers: .shift))
    XCTAssertEqual(fullScreenTarget.calls, 0)
    XCTAssertEqual(emojiTarget.calls, 0)
    XCTAssertTrue(window.unhandledSelectors.isEmpty)

    window.keyDown(with: keyEvent(3, characters: "f", modifiers: .function))
    window.keyDown(with: keyEvent(14, characters: "e", modifiers: .function))
    XCTAssertEqual(fullScreenTarget.calls, 1)
    XCTAssertEqual(emojiTarget.calls, 1)
    XCTAssertTrue(window.unhandledSelectors.isEmpty)

    config.setEnabled(false)
    window.keyDown(with: keyEvent(3, characters: "f"))
    XCTAssertEqual(fullScreenTarget.calls, 2)

    config.setEnabled(true)
    XCTAssertTrue(window.makeFirstResponder(otherView))
    window.keyDown(with: keyEvent(14, characters: "e"))
    XCTAssertEqual(emojiTarget.calls, 2)
  }
}
