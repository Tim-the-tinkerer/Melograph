import Foundation

/// Checks that Melograph's scales match Glyphone's interval patterns. Run with `--xor-self-test`.
enum ScaleSelfTest {
    static func run() -> Int32 {
        var failures: [String] = []
        func expect(_ condition: Bool, _ message: String) {
            if !condition {
                failures.append(message)
                print("FAIL \(message)")
            }
        }

        expect(PitchScale.major.pitchClasses(root: 0) == [0, 2, 4, 5, 7, 9, 11], "C major")
        expect(PitchScale.minor.pitchClasses(root: 0) == [0, 2, 3, 5, 7, 8, 10], "C minor")
        expect(PitchScale.pentatonic.pitchClasses(root: 0) == [0, 2, 4, 7, 9], "C pentatonic")
        expect(PitchScale.blues.pitchClasses(root: 0) == [0, 3, 5, 6, 7, 10], "C blues")
        expect(PitchScale.wholeTone.pitchClasses(root: 0) == [0, 2, 4, 6, 8, 10], "C whole tone")
        expect(PitchScale.chromatic.pitchClasses(root: 3).count == 12, "chromatic")
        expect(PitchScale.major.pitchClasses(root: 5) == [0, 2, 4, 5, 7, 9, 10], "F major")
        expect(PitchScale.blues.pitchClasses(root: 9) == [0, 2, 3, 4, 7, 9], "A blues")

        expect(PitchScale.major.snap(61, root: 0) == 60, "C# ties down to C in C major")
        expect(PitchScale.major.snap(66, root: 0) == 65, "F# ties down to F in C major")
        expect(PitchScale.minor.snap(63, root: 0) == 63, "Eb stays in C minor")
        expect(PitchScale.blues.snap(54, root: 0) == 54, "F# stays in C blues")
        expect(PitchScale.wholeTone.snap(65, root: 0) == 64, "F snaps down to E in C whole tone")
        expect(PitchScale.chromatic.snap(61, root: 0) == 61, "chromatic keeps C#")
        expect(PitchScale.pentatonic.snap(0, root: 0) == 0, "low C stays")
        expect(PitchScale.pentatonic.snap(127, root: 0) == 127, "high G stays in C pentatonic")

        let original = NoteEvent(id: 7, start: 1.25, duration: 0.5, pitch: 61, amplitude: 0.4, velocity: 80)
        let snapped = PitchScale.major.applied(to: [original], root: 0)
        expect(snapped.count == 1, "applied keeps the note")
        expect(snapped.first?.id == 7 && snapped.first?.pitch == 60, "applied snaps the pitch and keeps the id")
        expect(snapped.first?.start == 1.25 && snapped.first?.velocity == UInt8(80), "applied keeps timing and velocity")
        expect(PitchScale.chromatic.applied(to: [original], root: 5) == [original], "chromatic applied is unchanged")

        for scale in PitchScale.allCases {
            for root in 0..<12 {
                let classes = scale.pitchClasses(root: root)
                expect(!classes.isEmpty, "\(scale.rawValue) root \(root) has pitches")
                for pitch in 0...127 {
                    let chosen = Int(scale.snap(UInt8(pitch), root: root))
                    expect(classes.contains(chosen % 12), "\(scale.rawValue) snap \(pitch) from \(root) lands in scale")
                    let distance = abs(chosen - pitch)
                    for candidate in 0...127 where classes.contains(candidate % 12) {
                        let candidateDistance = abs(candidate - pitch)
                        if candidateDistance < distance || (candidateDistance == distance && candidate < chosen) {
                            expect(false, "\(scale.rawValue) snap \(pitch) from \(root) should be \(candidate), got \(chosen)")
                            break
                        }
                    }
                }
            }
        }

        if failures.isEmpty {
            print("Scale self-test passed (\(PitchScale.allCases.count) scales)")
            return 0
        }
        print("Scale self-test failed (\(failures.count))")
        return 1
    }
}
