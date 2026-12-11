import ArgumentParser
import Foundation

struct Completion: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "completion",
        abstract: "Print the shell completion script for zsh, bash, or fish",
        discussion: """
            Completes roost's commands, generators, and their options when you press Tab.

            zsh, in ~/.zshrc after compinit:
              source <(roost completion zsh)

            bash, in ~/.bashrc:
              source <(roost completion bash)

            fish, once:
              roost completion fish > ~/.config/fish/completions/roost.fish

            Without a shell, prints the script for the shell in $SHELL.
            """
    )

    enum Shell: String, CaseIterable, ExpressibleByArgument {
        case zsh, bash, fish
    }

    @Argument(help: "zsh, bash, or fish")
    var shell: Shell?

    func run() throws {
        guard let shell = shell ?? Self.loginShell() else {
            throw ValidationError("Name the shell: roost completion zsh, bash, or fish.")
        }
        print(RoostCLI.completionScript(for: CompletionShell(rawValue: shell.rawValue)!), terminator: "")
    }

    /// The shell `$SHELL` names, such as zsh for `/bin/zsh`.
    static func loginShell(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Shell? {
        environment["SHELL"].flatMap { Shell(rawValue: ($0 as NSString).lastPathComponent) }
    }
}
