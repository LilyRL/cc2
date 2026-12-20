pub const fg = struct {
    pub const red = fgAnsi(.red);
    pub const green = fgAnsi(.green);
    pub const yellow = fgAnsi(.yellow);
    pub const blue = fgAnsi(.blue);
    pub const magenta = fgAnsi(.magenta);
    pub const cyan = fgAnsi(.cyan);
    pub const black = fgAnsi(.black);
    pub const white = fgAnsi(.white);

    pub const rainbow = [6][]const u8{
        fgAnsi(.red),
        fgAnsi(.yellow),
        fgAnsi(.green),
        fgAnsi(.cyan),
        fgAnsi(.blue),
        fgAnsi(.magenta),
    };

    pub const bold = struct {
        pub const red = boldAnsi(.red);
        pub const green = boldAnsi(.green);
        pub const yellow = boldAnsi(.yellow);
        pub const blue = boldAnsi(.blue);
        pub const magenta = boldAnsi(.magenta);
        pub const cyan = boldAnsi(.cyan);
        pub const black = boldAnsi(.black);
        pub const white = boldAnsi(.white);

        pub const rainbow = [6][]const u8{
            boldAnsi(.red),
            boldAnsi(.yellow),
            boldAnsi(.green),
            boldAnsi(.cyan),
            boldAnsi(.blue),
            boldAnsi(.magenta),
        };
    };

    pub const underline = struct {
        pub const red = underlineAnsi(.red);
        pub const green = underlineAnsi(.green);
        pub const yellow = underlineAnsi(.yellow);
        pub const blue = underlineAnsi(.blue);
        pub const magenta = underlineAnsi(.magenta);
        pub const cyan = underlineAnsi(.cyan);
        pub const black = underlineAnsi(.black);
        pub const white = underlineAnsi(.white);

        pub const rainbow = [6][]const u8{
            underlineAnsi(.red),
            underlineAnsi(.yellow),
            underlineAnsi(.green),
            underlineAnsi(.cyan),
            underlineAnsi(.blue),
            underlineAnsi(.magenta),
        };
    };

    pub const high_intensity = struct {
        pub const red = hiFgAnsi(.red);
        pub const green = hiFgAnsi(.green);
        pub const yellow = hiFgAnsi(.yellow);
        pub const blue = hiFgAnsi(.blue);
        pub const magenta = hiFgAnsi(.magenta);
        pub const cyan = hiFgAnsi(.cyan);
        pub const black = hiFgAnsi(.black);
        pub const white = hiFgAnsi(.white);

        pub const rainbow = [6][]const u8{
            hiFgAnsi(.red),
            hiFgAnsi(.yellow),
            hiFgAnsi(.green),
            hiFgAnsi(.cyan),
            hiFgAnsi(.blue),
            hiFgAnsi(.magenta),
        };

        pub const bold = struct {
            pub const red = hiBoldAnsi(.red);
            pub const green = hiBoldAnsi(.green);
            pub const yellow = hiBoldAnsi(.yellow);
            pub const blue = hiBoldAnsi(.blue);
            pub const magenta = hiBoldAnsi(.magenta);
            pub const cyan = hiBoldAnsi(.cyan);
            pub const black = hiBoldAnsi(.black);
            pub const white = hiBoldAnsi(.white);

            pub const rainbow = [6][]const u8{
                hiBoldAnsi(.red),
                hiBoldAnsi(.yellow),
                hiBoldAnsi(.green),
                hiBoldAnsi(.cyan),
                hiBoldAnsi(.blue),
                hiBoldAnsi(.magenta),
            };

            pub const underline = struct {
                pub const red = hiBoldUnderlineAnsi(.red);
                pub const green = hiBoldUnderlineAnsi(.green);
                pub const yellow = hiBoldUnderlineAnsi(.yellow);
                pub const blue = hiBoldUnderlineAnsi(.blue);
                pub const magenta = hiBoldUnderlineAnsi(.magenta);
                pub const cyan = hiBoldUnderlineAnsi(.cyan);
                pub const black = hiBoldUnderlineAnsi(.black);
                pub const white = hiBoldUnderlineAnsi(.white);

                pub const rainbow = [6][]const u8{
                    hiBoldUnderlineAnsi(.red),
                    hiBoldUnderlineAnsi(.yellow),
                    hiBoldUnderlineAnsi(.green),
                    hiBoldUnderlineAnsi(.cyan),
                    hiBoldUnderlineAnsi(.blue),
                    hiBoldUnderlineAnsi(.magenta),
                };
            };
        };
    };
};

pub const bg = struct {
    pub const red = bgAnsi(.red);
    pub const green = bgAnsi(.green);
    pub const yellow = bgAnsi(.yellow);
    pub const blue = bgAnsi(.blue);
    pub const magenta = bgAnsi(.magenta);
    pub const cyan = bgAnsi(.cyan);
    pub const black = bgAnsi(.black);
    pub const white = bgAnsi(.white);

    pub const rainbow = [6][]const u8{
        bgAnsi(.red),
        bgAnsi(.yellow),
        bgAnsi(.green),
        bgAnsi(.cyan),
        bgAnsi(.blue),
        bgAnsi(.magenta),
    };

    pub const high_intensity = struct {
        pub const red = hiBgAnsi(.red);
        pub const green = hiBgAnsi(.green);
        pub const yellow = hiBgAnsi(.yellow);
        pub const blue = hiBgAnsi(.blue);
        pub const magenta = hiBgAnsi(.magenta);
        pub const cyan = hiBgAnsi(.cyan);
        pub const black = hiBgAnsi(.black);
        pub const white = hiBgAnsi(.white);

        pub const rainbow = [6][]const u8{
            hiBgAnsi(.red),
            hiBgAnsi(.yellow),
            hiBgAnsi(.green),
            hiBgAnsi(.cyan),
            hiBgAnsi(.blue),
            hiBgAnsi(.magenta),
        };
    };
};

pub const reset = "\x1b[0m";
pub const color_reset = "\x1b[0m";

const Color = enum(u8) {
    black = 0,
    red = 1,
    green = 2,
    yellow = 3,
    blue = 4,
    magenta = 5,
    cyan = 6,
    white = 7,

    fn digit(self: Color) []const u8 {
        const digits = "01234567";
        return digits[@backingInt(self)..][0..1];
    }
};

fn fgAnsi(color: Color) []const u8 {
    return "\x1b[0;3" ++ color.digit() ++ "m";
}

fn hiFgAnsi(color: Color) []const u8 {
    return "\x1b[0;9" ++ color.digit() ++ "m";
}

fn boldAnsi(color: Color) []const u8 {
    return "\x1b[1;3" ++ color.digit() ++ "m";
}

fn hiBoldAnsi(color: Color) []const u8 {
    return "\x1b[1;9" ++ color.digit() ++ "m";
}

fn underlineAnsi(color: Color) []const u8 {
    return "\x1b[4;3" ++ color.digit() ++ "m";
}

fn boldUnderlineAnsi(color: Color) []const u8 {
    return "\x1b[1;4;3" ++ color.digit() ++ "m";
}

fn hiBoldUnderlineAnsi(color: Color) []const u8 {
    return "\x1b[1;4;9" ++ color.digit() ++ "m";
}

fn bgAnsi(color: Color) []const u8 {
    return "\x1b[4" ++ color.digit() ++ "m";
}

fn hiBgAnsi(color: Color) []const u8 {
    return "\x1b[10" ++ color.digit() ++ "m";
}
