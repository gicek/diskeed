/// Decides how often the hardware is read.
///
/// With no window on screen, nobody sees the values, so only what the next look at a window needs is kept up.
public enum SamplingPolicy {
    /// Seconds between two reads of the volumes and ports. Mounting and ejecting are reported at once anyway, and
    /// a copy, scan or benchmark needs current values for its diagnosis.
    public static func hardwareInterval(onScreen: Bool, busy: Bool) -> Int { onScreen || busy ? 3 : 30 }

    /// Seconds between two reads of the processes. A rate is the average since the last read, so a longer interval
    /// misses no activity. Reading them is the most expensive part of a sample, so only a list of processes that is
    /// on screen gets the short interval. A window on another page does not.
    public static func processInterval(listShown: Bool) -> Int { listShown ? 1 : 5 }
}
