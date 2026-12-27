import Foundation

/// The AppleScript sent to Music. Kept here so a test on a Mac can compile every one of them.
public enum MusicScripts {
    /// One line per playlist: its number, a tab, its name.
    public static func playlists(_ filter: String) -> String {
        """
        tell application "Music"
        set ids to persistent ID of \(filter)
        set titleNames to name of \(filter)
        set out to {}
        repeat with i from 1 to count of ids
        set end of out to (item i of ids) & tab & (item i of titleNames)
        end repeat
        set AppleScript's text item delimiters to linefeed
        return out as text
        end tell
        """
    }

    public static let filters = ["(every playlist whose special kind is none)", "every user playlist"]

    public static func tracks(_ id: String) -> String {
        """
        tell application "Music"
        set wanted to first playlist whose persistent ID is \(ToolArgs.appleScriptString(id))
        set total to count of tracks of wanted
        if total is 0 then return ""
        if total > 300 then set total to 300
        set titleNames to name of tracks 1 thru total of wanted
        set singerNames to artist of tracks 1 thru total of wanted
        set out to {}
        repeat with i from 1 to total
        set end of out to (item i of titleNames) & " — " & (item i of singerNames)
        end repeat
        set AppleScript's text item delimiters to linefeed
        return out as text
        end tell
        """
    }

    /// Answers "+" and the song when the wanted playlist plays, "bos" when it is empty, "" when that could not be confirmed.
    public static func play(_ id: String, track: Int?, shuffle: Bool?) -> String {
        let start = track.map { "play track \($0) of wanted" } ?? "play wanted"
        let again = shuffle == true ? "play (some track of wanted)" : "play track \(track ?? 1) of wanted"
        return """
        on fits(wantedID)
            tell application "Music"
                repeat 6 times
                    delay 0.25
                    try
                        if player state is playing then
                            if persistent ID of current playlist is wantedID then return true
                        end if
                    end try
                end repeat
                try
                    set nowID to persistent ID of current track
                    if player state is playing and (exists (first track of (first playlist whose persistent ID is wantedID) whose persistent ID is nowID)) then return true
                end try
            end tell
            return false
        end fits
        tell application "Music"
            set wantedID to \(ToolArgs.appleScriptString(id))
            set wanted to first playlist whose persistent ID is wantedID
            if (count of tracks of wanted) is 0 then return "bos"
            \(shuffle.map { "set shuffle enabled to \($0)" } ?? "")
            \(start)
        end tell
        if not fits(wantedID) then
            tell application "Music"
                stop
                \(again)
            end tell
            if not fits(wantedID) then return ""
        end if
        tell application "Music" to return "+" & (name of current track) & " — " & (artist of current track)
        """
    }
}
