import Testing
@testable import RoostCLI

@Suite("Field parser names")
struct FieldParserTests {
    @Test("A reference can delete its records with the one they point to")
    func cascade() throws {
        let fields = try FieldParser.parse(["monitor:reference:cascade", "owner:reference", "note:text:optional"])
        #expect(fields[0].sqlDefinition == #""monitor_id" UUID NOT NULL REFERENCES "monitors"("id") ON DELETE CASCADE"#)
        #expect(fields[1].sqlDefinition == #""owner_id" UUID NOT NULL REFERENCES "owners"("id")"#)
        #expect(fields[2].isOptional)
        #expect(throws: FieldParserError.self) { try FieldParser.parse(["title:string:cascade"]) }
        #expect(throws: FieldParserError.self) { try FieldParser.parse(["monitor:reference:cascad"]) }
    }

    @Test("Migration columns match Spectro's spelling of the generated Swift property", arguments: [
        ("oauth2Token:string", "oauth2_token"), ("oauth2_token:string", "oauth2_token"),
        ("v2Owner:reference", "v2_owner_id"), ("client_oauth2Token:string", "client_oauth2_token"),
    ])
    func column(argument: String, expected: String) throws {
        let field = try #require(FieldParser.parse([argument]).first)
        #expect(field.columnName == expected)
    }

    // swift-roost's ControllerMacroTests checks the framework's copy of `pluralize`
    // against this same list, so the names generated code uses are the ones
    // `@Resource` expects.
    @Test("Names are pluralized as @Resource names views and contexts", arguments: [
        // Regular
        ("Bookmark", "Bookmarks"), ("Box", "Boxes"), ("Match", "Matches"), ("Dish", "Dishes"),
        ("Class", "Classes"), ("Day", "Days"),
        // Irregular
        ("Person", "People"), ("Child", "Children"), ("Status", "Statuses"), ("Index", "Indices"),
        // Words in us, is, y and f
        ("Bus", "Buses"), ("Campus", "Campuses"), ("Virus", "Viruses"), ("Analysis", "Analyses"),
        ("Category", "Categories"), ("Leaf", "Leaves"), ("Knife", "Knives"),
        // Already plural
        ("Bookmarks", "Bookmarks"), ("Buses", "Buses"), ("Categories", "Categories"),
        ("People", "People"), ("Children", "Children"),
        // Several words
        ("BlogPost", "BlogPosts"), ("ReadingList", "ReadingLists"), ("UserCategory", "UserCategories"),
    ])
    func plurals(singular: String, plural: String) {
        #expect(pluralize(singular) == plural)
    }

    @Test("Names read as words, as @Resource titles pages", arguments: [
        ("Bookmark", "Bookmark"), ("ReadingList", "Reading list"), ("HTTPLog", "HTTP log"), ("UserAPIKey", "User API key"),
    ])
    func words(name: String, words: String) {
        #expect(humanize(name) == words)
    }
}
