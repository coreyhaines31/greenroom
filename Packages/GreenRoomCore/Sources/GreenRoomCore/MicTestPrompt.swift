import Foundation

/// Writes `ai-prompt.md`: a prompt to paste into a chatbot along with the clips. It says what
/// the chatbot can't hear for itself: whether the clips are one performance, which files were
/// made equally loud, and what Green Room measured.
public enum MicTestPrompt {
    public static func text(_ session: MicTestSession) -> String {
        var parts = [opening(session), clipsSection(session), measurements(session)]
        let notes = notes(session)
        if !notes.isEmpty {
            parts.append("Things to know about these clips:\n\n" + notes.map { "- \($0)" }.joined(separator: "\n"))
        }
        parts.append(request(session))
        return parts.joined(separator: "\n\n") + "\n"
    }

    static func opening(_ session: MicTestSession) -> String {
        let when = dateFormatter.string(from: session.recordedAt)
        guard session.clips.count > 1 else {
            return """
                # How does this microphone sound for my voice?

                I use this microphone for spoken voice: video calls, screen recordings, and podcasts. I recorded \
                myself on it with Green Room's mic test on \(when). Listen to the attached clip and tell me how it \
                sounds for speech and what would improve it.
                """
        }
        return """
            # Which of these microphones sounds best for my voice?

            I'm choosing a microphone for spoken voice: video calls, screen recordings, and podcasts. I recorded \
            myself on \(session.clips.count) microphones with Green Room's mic test on \(when). Listen to the \
            attached clips and tell me which microphone sounds best for speech, and why.
            """
    }

    /// Whether the clips are one performance decides how much a difference between them means.
    static func takes(_ session: MicTestSession) -> String {
        if session.clips.count < 2 { return "The clip is one take of me speaking." }
        if session.simultaneous {
            return """
                All \(session.clips.count) microphones recorded at the same moment, so every clip is the same take. \
                Any difference between clips comes from the microphone and where it sat, not from how I spoke.
                """
        }
        if Set(session.clips.map(\.take)).count == session.clips.count {
            return """
                These are separate takes: the microphones recorded one at a time, and I repeated the same phrase for \
                each. My delivery and my distance from the microphone vary a little between clips, so small \
                differences in level, pace, or energy are me, not the microphone.
                """
        }
        return """
            Clips with the same take number recorded at the same moment, so they are the same take. Clips with \
            different take numbers are separate takes: I repeated the same phrase, so small differences in level, \
            pace, or energy between them are me, not the microphone.
            """
    }

    static func clipsSection(_ session: MicTestSession) -> String {
        let level = number(session.levelMatch.target)
        let target = session.levelMatch.measure == .loudness ? "\(level) LUFS" : "a speech level of \(level) dBFS"
        let rows = session.clips.map { clip in
            [
                clip.name, clip.transport.label, kilohertz(clip.nativeSampleRate), String(clip.take),
                "`\(clip.file)`", "`\(clip.matchedFile)`", signed(clip.matchGainDB) + " dB"
            ]
        }
        return """
            ## The clips

            \(takes(session))

            Each microphone has two files. Both are mono 16-bit WAV at \(kilohertz(session.sampleRate)), about \
            \(Int(session.seconds.rounded())) seconds long.

            - The as-recorded file is what the microphone captured at its current gain. Use it to judge noise, hiss, \
            and whether the recording level is healthy.
            - The level-matched file is the same recording with one fixed gain applied, so every microphone's speech \
            plays equally loud (\(target)). A louder clip tends to sound better, so compare tone on these files. \
            Nothing else was changed: no EQ, noise reduction, or compression. The gain moves the noise with the \
            voice, so a microphone's signal-to-noise ratio is the same in both of its files.

            \(table(["Microphone", "Connection", "Native rate", "Take", "As recorded", "Level-matched", "Gain"], rows))
            """
    }

    static func measurements(_ session: MicTestSession) -> String {
        let rows = session.clips.map { clip in
            [
                clip.name, number(clip.metrics.speechDBFS), number(clip.metrics.noiseFloorDBFS),
                number(clip.metrics.snrDB), clip.metrics.loudnessLUFS.map(number) ?? "n/a",
                number(clip.metrics.truePeakDBFS), String(clip.metrics.clippedSamples), number(clip.balance.lowDB),
                number(clip.balance.midDB), number(clip.balance.highDB), number(clip.balance.sibilanceDB)
            ]
        }
        let header = [
            "Microphone", "Speech level", "Noise floor", "Signal-to-noise", "Loudness", "True peak", "Clipped samples",
            "Low", "Mid", "High", "Sibilance"
        ]
        return """
            ## Measurements

            Green Room measured these on the as-recorded files. Treat them as evidence to check against what you \
            hear, not as the verdict.

            \(table(header, rows))

            - Speech level, noise floor, and true peak are in dBFS, where 0 is the loudest a file can hold. Speech \
            level is the louder half of the clip. Noise floor is its quietest tenth: the room and the microphone's \
            own hiss.
            - Signal-to-noise is speech level minus noise floor, in dB. Higher is cleaner.
            - Loudness is integrated loudness in LUFS (ITU-R BS.1770).
            - Low (under 250 Hz), Mid (250 Hz to 4 kHz), High (over 4 kHz), and Sibilance (5 to 9 kHz, part of High) \
            are each band's share of the speech energy, in dB below the total, so numbers nearer 0 mean more of the \
            sound is in that band. Compare a band across microphones: more Low suggests boom or a close microphone, \
            less High suggests a dull or muffled one, and more Sibilance suggests harsh "s" sounds.
            """
    }

    /// Facts the numbers imply that a listener wouldn't know to look for.
    static func notes(_ session: MicTestSession) -> [String] {
        var notes: [String] = []
        for clip in session.clips {
            if clip.metrics.clippedSamples > 0 {
                notes.append("""
                    \(clip.name) clipped: \(clip.metrics.clippedSamples) samples hit full scale, so its gain was too \
                    high for this take. Distortion on its loud syllables comes from that setting.
                    """)
            }
            if clip.nativeSampleRate > 0, clip.nativeSampleRate < 44_100 {
                let why = clip.transport == .bluetooth ? " (a Bluetooth headset in call mode)" : ""
                notes.append("""
                    \(clip.name) ran at \(kilohertz(clip.nativeSampleRate))\(why), so it captured nothing above \
                    \(kilohertz(clip.nativeSampleRate / 2)). Its file is \(kilohertz(session.sampleRate)) like the \
                    others, but the missing highs are the microphone's real limit.
                    """)
            }
            if clip.channels > 1 {
                notes.append("""
                    \(clip.name) delivers \(clip.channels) channels. Its clip is channel \(clip.channelUsed) alone, \
                    the loudest one, not a mix.
                    """)
            }
            if clip.metrics.speechDBFS <= LevelMatch.silentDBFS {
                notes.append("""
                    \(clip.name) recorded close to silence, as if muted or on the wrong input, so its level-matched \
                    file was left at the recorded level.
                    """)
            }
        }
        for failure in session.failures {
            notes.append("\(failure.name) was meant to be in this test and has no clip: \(failure.reason)")
        }
        return notes
    }

    static func request(_ session: MicTestSession) -> String {
        let qualities = """
            clarity (are words and consonants easy to follow), warmth (body in the voice without boom), noise (hiss, \
            hum, and room tone), room echo (how much room you hear around the voice), sibilance (harsh "s" and "sh"), \
            and proximity effect (bass boost from speaking close to the microphone)
            """
        let start = """
            ## What to tell me

            Start by saying how you examined the clips: by listening to the audio, by analyzing the files with code, \
            or from the measurements alone because you couldn't open the audio. If any file in the table didn't \
            arrive, name it.
            """
        guard session.clips.count > 1 else {
            return """
                \(start)

                Then give me:

                1. Your overall judgment of this microphone for spoken voice, in one sentence.
                2. What you notice about each of these: \(qualities).
                3. Anything where your impression disagrees with the measurements, and which one you trust.
                4. One change to try, such as distance, angle, or gain.
                """
        }
        return """
            \(start)

            Then give me:

            1. Your pick for spoken voice, in one sentence.
            2. All \(session.clips.count) microphones ranked from best to worst, with the one or two reasons that \
            decided each place.
            3. For each microphone, what you notice about each of these: \(qualities).
            4. Anything where your impression disagrees with the measurements, and which one you trust.
            5. One change to try with your pick, such as distance, angle, or gain.

            If two microphones are too close to call, say so instead of forcing a winner, and say what further \
            recording would separate them.
            """
    }

    static func table(_ header: [String], _ rows: [[String]]) -> String {
        // A pipe in a mic's name would split its cell in two.
        let cells = rows.map { $0.map { $0.replacingOccurrences(of: "|", with: "/") } }
        let lines = [header, header.map { _ in "---" }] + cells
        return lines.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
    }

    static func number(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    static func signed(_ value: Double) -> String {
        String(format: "%+.1f", value)
    }

    /// "48 kHz", "44.1 kHz".
    static func kilohertz(_ rate: Double) -> String {
        let value = rate / 1000
        return (value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)) + " kHz"
    }

    /// UTC, so the prompt reads the same wherever it's opened.
    static var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH:mm 'UTC'"
        return formatter
    }
}
