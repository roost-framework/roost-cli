import Testing
@testable import RoostCLI

@Suite("Field parser names")
struct FieldParserTests {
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
