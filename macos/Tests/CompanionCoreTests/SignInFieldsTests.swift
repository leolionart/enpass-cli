import Testing
@testable import CompanionCore

private func choose(_ fields: PageField...) -> [Int?] {
    let (login, password) = PageField.choose(fields)
    return [login, password]
}

@Test func passwordGoesToItsFieldWhereverTheCaretIs() {
    // caret in the account, in the password, and nowhere
    #expect(choose(PageField(focused: true), PageField(secure: true)) == [0, 1])
    #expect(choose(PageField(hint: "Email"), PageField(secure: true, focused: true)) == [0, 1])
    #expect(choose(PageField(hint: "Email"), PageField(secure: true)) == [0, 1])
    // a sign-in in two steps
    #expect(choose(PageField(focused: true, hint: "Email")) == [0, nil])
    #expect(choose(PageField(secure: true, focused: true)) == [nil, 0])
    // shown with the eye
    #expect(choose(PageField(focused: true, hint: "Email"), PageField(hint: "Mật khẩu")) == [0, 1])
}

@Test func otherFieldsOfAPageAreLeftAlone() {
    let search = PageField(focused: true, hint: "Search")
    #expect(choose(search, PageField(hint: "Email"), PageField(secure: true)) == [1, 2])
    #expect(choose(search) == [nil, nil])
    #expect(choose(PageField(hint: "City"), PageField(secure: true, focused: true)) == [nil, 1])
    #expect(choose(PageField(focused: true, hint: "One-time code")) == [nil, nil])
}
