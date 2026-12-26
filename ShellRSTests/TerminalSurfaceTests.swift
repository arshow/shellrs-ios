import Testing
import UIKit

@testable import ShellRS

@MainActor
@Suite(.serialized)
struct TerminalSurfaceTests {
    @Test func anOldHostCannotDetachTheSurfaceFromItsSuccessor() {
        let surface = TerminalSurface(fontSize: 13)
        surface.feed(Data("still-here".utf8))
        let old = TerminalSurfaceHost(surface: surface)
        let next = TerminalSurfaceHost(surface: surface)
        #expect(old.subviews.isEmpty)
        #expect(surface.view.superview === next)
        surface.detach(from: old)
        #expect(surface.view.superview === next)
        #expect(surface.text.contains("still-here"))
        surface.detach(from: next)
        #expect(surface.view.superview == nil)
    }

    @Test func resizingReportsPixelsEvenWhenTheCharacterGridDoesNotChange() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }

        let surface = TerminalSurface(fontSize: 13)
        let host = TerminalSurfaceHost(surface: surface)
        controller.view.addSubview(host)
        var reported: [TerminalSize] = []
        surface.onResize = { reported.append($0) }

        func layout(width: CGFloat, height: CGFloat) {
            host.frame = CGRect(x: 0, y: 0, width: width, height: height)
            host.layoutIfNeeded()
            surface.view.setNeedsLayout()
            surface.view.layoutIfNeeded()
        }

        layout(width: 500, height: 300)
        let first = try #require(reported.last)
        let count = reported.count
        layout(width: 500, height: 300)
        #expect(reported.count == count)
        layout(width: 501, height: 300)
        let last = try #require(reported.last)
        #expect(last.columns == first.columns)
        #expect(last.rows == first.rows)
        #expect(last.width != first.width)
        #expect(reported.count == count + 1)
        layout(width: 0, height: 0)
        #expect(reported.count == count + 1)
        #expect(reported.allSatisfy { $0.isValid })
    }

    @Test func changingHostsBehindAFormDoesNotStealItsKeyboardFocus() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let surface = TerminalSurface(fontSize: 13)
        let old = TerminalSurfaceHost(surface: surface)
        controller.view.addSubview(old)
        old.frame = CGRect(x: 0, y: 0, width: 500, height: 300)
        surface.focus()
        surface.setFocusAllowed(false)
        #expect(!surface.view.isFirstResponder)

        let field = UITextField(frame: CGRect(x: 0, y: 320, width: 200, height: 44))
        controller.view.addSubview(field)
        field.becomeFirstResponder()
        let next = TerminalSurfaceHost(surface: surface, allowsFocus: false)
        controller.view.addSubview(next)
        next.frame = old.frame
        next.layoutIfNeeded()
        surface.detach(from: old)
        surface.attachedToWindow()
        #expect(field.isFirstResponder)
        #expect(!surface.view.isFirstResponder)
        #expect(surface.view.superview === next)
    }

    /// SwiftTerm's keyboard button over the keyboard hides it, as its symbol
    /// says; the menu swaps the keyboard and the function keys.
    @Test func theKeyboardButtonHidesTheKeyboardAndTheMenuHasTheFunctionKeys() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let surface = TerminalSurface(fontSize: 13)
        let host = TerminalSurfaceHost(surface: surface)
        controller.view.addSubview(host)
        host.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let accessory = try #require(surface.view.inputAccessoryView)
        // SwiftTerm lays out its keys once given its size, as over the keyboard.
        accessory.bounds = CGRect(x: 0, y: 0, width: 400, height: 36)
        let button = try #require(
            accessory.subviews.lazy.compactMap { $0 as? UIButton }.first {
                $0.actions(forTarget: accessory, forControlEvent: .touchDown)?
                    .contains("toggleInputKeyboard:") == true
            })

        surface.focus()
        #expect(surface.view.isFirstResponder)
        button.sendActions(for: .touchDown)
        #expect(!surface.view.isFirstResponder)
        #expect(surface.view.inputView == nil)

        // 功能键 and back to the keyboard, the terminal taking the keys.
        surface.toggleFunctionKeys()
        #expect(surface.view.isFirstResponder)
        #expect(surface.view.inputView != nil)
        surface.toggleFunctionKeys()
        #expect(surface.view.isFirstResponder)
        #expect(surface.view.inputView == nil)

        // The button hides the function keys too; the keyboard comes next.
        surface.toggleFunctionKeys()
        button.sendActions(for: .touchDown)
        #expect(!surface.view.isFirstResponder)
        surface.focus()
        #expect(surface.view.isFirstResponder)
        #expect(surface.view.inputView == nil)
    }

    /// What AI 助手's `read_terminal` gets: the last lines, a line the
    /// terminal wrapped as the one it is, the blank ones under the last left
    /// out, and whether a full-screen program shows.
    @Test func theAssistantReadsTheLastLinesAsTheyWereWritten() {
        let surface = TerminalSurface(fontSize: 13)
        let long = String(repeating: "x", count: 300)
        surface.feed(Data("one\r\ntwo  \r\n\(long)\r\n\r\nthree\r\n\r\n\r\n".utf8))
        #expect(surface.recentText(lines: 2) == .init(text: "\nthree", fullScreen: false))
        #expect(surface.recentText(lines: 5).text == "one\ntwo\n\(long)\n\nthree")
        #expect(surface.recentText(lines: 0).text == "three")

        surface.feed(Data("\u{1b}[?1049h\u{1b}[Htop - load 0.42".utf8))
        let screen = surface.recentText(lines: 200)
        #expect(screen.fullScreen)
        #expect(screen.text == "top - load 0.42")
        surface.feed(Data("\u{1b}[?1049l".utf8))
        #expect(!surface.recentText(lines: 1).fullScreen)
    }

    /// 插入终端: the command takes the place of what was typed on the
    /// shell's line, and nothing runs it; not over a full-screen program,
    /// and a command of several lines only where the program takes a paste
    /// whole.
    @Test func aCommandGoesOnTheShellsLineOnlyWhereItCan() {
        let surface = TerminalSurface(fontSize: 13)
        var typed: [Data] = []
        surface.onInput = { typed.append($0) }
        #expect(surface.insertCommand("df -h") == nil)
        #expect(typed == [Data("\u{05}\u{15}df -h".utf8)])

        #expect(surface.insertCommand("cd /tmp\nls") == .multiline)
        surface.feed(Data("\u{1b}[?2004h".utf8))
        #expect(surface.insertCommand("cd /tmp\nls") == nil)
        #expect(typed.last == Data("\u{05}\u{15}\u{1b}[200~cd /tmp\rls\u{1b}[201~".utf8))

        surface.feed(Data("\u{1b}[?1049h".utf8))
        #expect(surface.insertCommand("df -h") == .fullScreen)
        #expect(typed.count == 2)
    }

    /// 执行 presses Enter after it, several lines or not.
    @Test func aCommandToRunIsFollowedByEnter() {
        let surface = TerminalSurface(fontSize: 13)
        var typed: [Data] = []
        surface.onInput = { typed.append($0) }
        #expect(surface.insertCommand("df -h", run: true) == nil)
        #expect(surface.insertCommand("cd /tmp\nls", run: true) == nil)
        #expect(typed == [Data("\u{05}\u{15}df -h\r".utf8), Data("\u{05}\u{15}cd /tmp\rls\r".utf8)])
        surface.feed(Data("\u{1b}[?1049h".utf8))
        #expect(surface.insertCommand("df -h", run: true) == .fullScreen)
        #expect(typed.count == 2)
    }

    /// A tool docked under the terminal has the on-screen keyboard's room:
    /// the terminal does not take the keys, not even as UIKit gives them
    /// back when a menu closes, until the user asks for them.
    @Test func aDockedToolKeepsTheKeyboardDownUntilAskedFor() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let surface = TerminalSurface(fontSize: 13)
        let host = TerminalSurfaceHost(surface: surface)
        controller.view.addSubview(host)
        host.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        var wanted = 0
        surface.onKeyboardWanted = { wanted += 1 }
        func keyboard(_ height: CGFloat) {
            let screen = scene.screen.bounds
            NotificationCenter.default.post(
                name: UIResponder.keyboardWillChangeFrameNotification, object: nil,
                userInfo: [
                    UIResponder.keyboardFrameEndUserInfoKey: CGRect(
                        x: 0, y: screen.height - height, width: screen.width, height: height)
                ])
        }

        surface.focus()
        keyboard(330)
        #expect(surface.view.isFirstResponder)
        surface.setYieldsKeyboard(true)
        keyboard(0)
        #expect(!surface.view.isFirstResponder)
        surface.focus()
        #expect(!surface.view.becomeFirstResponder())
        #expect(wanted == 0)
        // As a tap on it does.
        surface.focus(asked: true)
        #expect(surface.view.isFirstResponder)
        #expect(wanted == 1)

        // Only the row of keys over an attached keyboard: it takes no room.
        keyboard(60)
        surface.setYieldsKeyboard(true)
        #expect(surface.view.isFirstResponder)
        surface.setYieldsKeyboard(false)
    }
}
