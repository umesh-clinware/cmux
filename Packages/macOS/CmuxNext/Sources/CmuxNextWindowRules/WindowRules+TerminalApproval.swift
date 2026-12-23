/// The approval dialog a harness draws on its terminal's screen (cmux-window-rules `tabs_approval`).
extension WindowRules {
    public nonisolated struct TerminalApproval: Decodable, Equatable, Sendable {
        public nonisolated struct Option: Decodable, Equatable, Sendable {
            /// The number the dialog draws before it.
            public var key: UInt32
            public var label: String

            public init(key: UInt32, label: String) {
                self.key = key
                self.label = label
            }
        }

        /// Of everything the dialog asks: another command under the same question has another id.
        public var id: String
        public var question: String
        public var header: String?
        public var command: String?
        /// The dialog's other rows, in order.
        public var detail: [String]
        public var options: [Option]

        public init(id: String, question: String, header: String? = nil, command: String? = nil, detail: [String] = [], options: [Option]) {
            self.id = id
            self.question = question
            self.header = header
            self.command = command
            self.detail = detail
            self.options = options
        }
    }

    /// The dialog on `screen`; nil when it shows none that can be read.
    public nonisolated func terminalApproval(screen: String) -> TerminalApproval? {
        struct Request: Encodable { var screen: String }
        struct Reply: Decodable { var approval: TerminalApproval? }
        return call("window_tabs_terminal_approval", Request(screen: screen), as: Reply.self)?.approval
    }

    /// The keys that pick `option` of the dialog `id` on `screen`, a read made now; nil when it no longer shows that dialog.
    public nonisolated func terminalApprovalKeys(screen: String, option: TerminalApproval.Option, of id: String) -> [String]? {
        struct Request: Encodable { var screen: String, key: UInt32, label: String, id: String }
        struct Reply: Decodable { var keys: [String]? }
        return call("window_tabs_terminal_approval_keys", Request(screen: screen, key: option.key, label: option.label, id: id), as: Reply.self)?.keys
    }
}
