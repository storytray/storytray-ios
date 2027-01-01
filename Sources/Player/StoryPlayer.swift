/// For an app that does not hold the player, for example after it removed the row that opened it.
public enum StoryPlayer {
    /// Close the player that is open now, however it was opened. It counts as `close()` does, and `onClose`
    /// is called once. Without an open player this does nothing.
    @MainActor public static func closeCurrent() {
        StoryPlayerViewController.closeOpenPlayers()
    }
}
