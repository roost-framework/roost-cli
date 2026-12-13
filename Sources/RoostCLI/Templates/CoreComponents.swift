import ArgumentParser
import Foundation

/// Shared by new projects and the first browser generator run in an older project.
enum CoreComponents {
    // Core is a Swift type. CoreComponents.swift also has to be unique in the target.
    private static let names = ["Core", "CoreComponents"]

    private static func path(in context: ProjectContext) -> String {
        "Sources/\(context.appName)/Views/Components/CoreComponents.swift"
    }

    static func checkModel(_ name: String, in context: ProjectContext, installing: Bool = false) throws {
        if names.contains(name), installing || FileManager.default.fileExists(atPath: "\(context.root)/\(path(in: context))") {
            throw ValidationError("'\(name)' conflicts with the app's CoreComponents.swift. Choose a different model name.")
        }
    }

    static func missing(in context: ProjectContext) throws -> [(String, String)] {
        let path = path(in: context)
        if FileManager.default.fileExists(atPath: "\(context.root)/\(path)") { return [] }
        for name in names where FileManager.default.fileExists(atPath: "\(context.root)/Sources/\(context.appName)/Models/\(name).swift") {
            throw ValidationError("Cannot add CoreComponents.swift alongside Models/\(name).swift. Rename the conflicting model first.")
        }
        return [(path, source)]
    }

    static let source = ##"""
    import Roost

    /// Application components for HTML and live templates. Customize these here.
    enum Core {
        static func button(
            type: String = "button", command: String? = nil, commandfor: String? = nil,
            content: ESWLiveRender
        ) -> ESWLiveRender {
            #live("""
            <button type={type} command={command} commandfor={commandfor}>{content}</button>
            """)
        }

        static func flash(message: String, error: Bool = false) -> ESWLiveRender {
            let role = error ? "alert" : "status"
            return #live("""
            <p role={role}>{message}</p>
            """)
        }

        static func card(content: ESWLiveRender) -> ESWLiveRender {
            #live("<article>{content}</article>")
        }

        static func badge(content: ESWLiveRender) -> ESWLiveRender {
            #live("<mark>{content}</mark>")
        }

        static func table(content: ESWLiveRender) -> ESWLiveRender {
            #live("""
            <div class="overflow-auto"><table>{content}</table></div>
            """)
        }

        /// Open with <Core.button command="show-modal" commandfor="my-id">…</Core.button>.
        /// Keep the id stable across live updates and unique within the page.
        static func modal(id: String, title: String, content: ESWLiveRender) -> ESWLiveRender {
            let heading = id + "-title"
            return #live("""
            <dialog id={id} aria-labelledby={heading}>
                <article>
                    <header>
                        <h2 id={heading}>{title}</h2>
                        <Core.button command="close" commandfor={id}>Cancel</Core.button>
                    </header>
                    {content}
                </article>
            </dialog>
            """)
        }

        /// Put the entire form inside the confirmation. Only its submit button commits the action.
        static func confirmation(id: String, label: String, title: String, content: ESWLiveRender) -> ESWLiveRender {
            #live("""
            <Core.button command="show-modal" commandfor={id}>{label}</Core.button>
            <Core.modal id={id} title={title}>{content}</Core.modal>
            """)
        }

        /// An empty choice is distinct from an explicit "No".
        static func optionalBoolean(field: FormInput, label: String) -> ESWLiveRender {
            let errorID = field.errors.isEmpty ? nil : field.name + "-errors"
            return #live("""
            <label for={field.name}>{label}</label>
            <select id={field.name} name={field.name} aria-describedby={errorID} aria-invalid={!field.errors.isEmpty}>
                <option value="" selected={field.value.isEmpty}>Not set</option>
                <option value="false" selected={field.value == "false"}>No</option>
                <option value="true" selected={field.value == "true"}>Yes</option>
            </select>
            <small :if={!field.errors.isEmpty} id={errorID} role="alert">{field.errors.joined(separator: " ")}</small>
            """)
        }
    }

    """##
}
