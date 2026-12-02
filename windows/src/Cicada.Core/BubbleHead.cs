// Copyright 2026 CognivexAI. Apache License 2.0.
namespace Cicada;

/// The bubble's head row, as the Mac's: the pair and the minutes pill on the left, the clock and
/// the buttons on the right, in a fixed width. When they don't all fit, the clock goes first (the
/// pill says something you act on; the clock is in the call app too), then the pill is cut short;
/// the buttons keep a comfortable size and only shrink if even that isn't enough. The X is never
/// pushed off the edge.
public static class BubbleHead
{
    public const double ButtonSize = 30, TightButtonSize = 26;
    /// The gap before the buttons.
    public const double ButtonsGap = 2;
    /// The narrowest a cut-short pill gets: below that it says nothing.
    public const double PillMin = 48;

    /// `ShowClock`; `PillMax`: the pill's widest (with its gap), null when it fits whole.
    public readonly record struct Fit(bool ShowClock, double? PillMax, double Button);

    /// Widths as laid out: `left` the icon and the pair with their gaps, `pill` the pill with its
    /// gap (0 without one), `clock` the dot and the time (0 when not listening).
    public static Fit For(double width, double left, double pill, double clock, int buttons)
    {
        double Buttons(double size) => buttons * size + ButtonsGap;
        var need = left + pill + Buttons(ButtonSize);
        if (need + clock <= width) return new(clock > 0, null, ButtonSize);
        if (need <= width) return new(false, null, ButtonSize);
        var room = width - left - Buttons(ButtonSize);
        if (room >= PillMin) return new(false, room, ButtonSize);
        room = width - left - Buttons(TightButtonSize);
        return new(false, pill > 0 && room < pill ? Math.Max(0, room) : null, TightButtonSize);
    }
}
