/// When Muse has to stay out of a conversation. Every device says the same.
/// These are only instructions: the app cannot tell who the user is talking to.
enum MuseManners {
    static let pause = "Muse, hang on"
    static let resume = "Muse, I'm back"

    /// Part of the commands, which Muse reads before every answer.
    static let rule = "On a call you also hear the user talking to other people. If words are clearly meant for someone else, or come from another person or a TV, do nothing and stay completely silent: no answer and no command. If you are not sure they were meant for you, do not act on them. The user's requests do not have to say your name. When the user says \"\(pause)\", say only \"Okay\". From then on ignore everything, start nothing new and stay silent, until the user says \"\(resume)\". Then say only \"I'm here\", and how any unfinished task ended. Telling you to stop always counts, even while you wait."

    /// Sent along with results during a call.
    static let reminder = "Stay silent about words meant for someone else. After \"\(pause)\", stay silent and start nothing new until \"\(resume)\"."
}
