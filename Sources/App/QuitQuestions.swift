import Foundation

/// What Quit asks before the app goes: one question for each kind of work
/// that quitting would cut short. The first answer "stay" ends the quit.
@MainActor
enum QuitQuestions {
  struct Question {
    let title: String
    let message: String
    /// The button that keeps the app open.
    let stay: String
    var onStay: () -> Void = {}
  }

  /// A running operation comes first: it is the work that stops at once.
  static func pending(
    operations: OperationCenter?, edits: RemoteEdits?, showServerChanges: @escaping () -> Void
  ) -> [Question] {
    var questions: [Question] = []
    if let warning = operations?.quitWarning {
      questions.append(
        Question(
          title: String(localized: "Quit before the operation finishes?"), message: warning,
          stay: String(localized: "Cancel")))
    }
    if let warning = edits?.quitWarning {
      questions.append(
        Question(
          title: String(localized: "Quit before the changes are uploaded?"), message: warning,
          stay: String(localized: "Review Changes…"), onStay: showServerChanges))
    }
    return questions
  }

  /// True when the user chose to quit at every question; `ask` returns that
  /// choice for one of them.
  static func quits(_ questions: [Question], ask: (Question) -> Bool) -> Bool {
    for question in questions where !ask(question) {
      question.onStay()
      return false
    }
    return true
  }
}
