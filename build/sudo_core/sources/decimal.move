/// Defines a fixed-point decimal type with 18 digits of decimal precision.

module sudo_core::decimal {
    use sudo_core::rate::{Self, Rate};

    // Unsigned Decimal
    struct Decimal has copy, drop, store {
        value: u256,
    }

    // Identity
    const WAD: u256 = 1_000_000_000_000_000_000;
    // Half of identity - defined as a mathematical relationship
    const HALF_WAD: u256 = WAD / 2;
    // Maximum u64 value - defined as a mathematical relationship
    const MAX_U64: u256 = 18_446_744_073_709_551_615; // 0xFFFF_FFFF_FFFF_FFFF
    // Maximum u128 value - defined as a mathematical relationship
    const MAX_U128: u256 = 340_282_366_920_938_463_463_374_607_431_768_211_455; // 0xFFFF_FFFF_FFFF_FFFF_FFFF_FFFF_FFFF_FFFF
    // Maximum u256 value
    const MAX_U256: u256 = 115792089237316195423570985008687907853269984665640564039457584007913129639935; // 2^256 - 1
    // Maximum u64 value with decimal precision - defined as a mathematical relationship
    const DECIMAL_MAX: u256 = MAX_U64 * WAD;

    // Error codes
    const ERR_DECIMAL_OVERFLOW: u64 = 1;
    const ERR_DECIMAL_DIVISION_BY_ZERO: u64 = 2;

    public fun one(): Decimal {
        Decimal { value: WAD }
    }

    public fun zero(): Decimal {
        Decimal { value: 0 }
    }

    public fun from_raw(value: u256): Decimal {
        assert!(value <= DECIMAL_MAX, ERR_DECIMAL_OVERFLOW);
        Decimal { value }
    }

    public fun from_u64(value: u64): Decimal {
        Decimal {
            value: (value as u256) * WAD,
        }
    }

    public fun from_u128(value: u128): Decimal {
        Decimal {
            value: (value as u256) * WAD,
        }
    }

    public fun from_rate(r: Rate): Decimal {
        Decimal {
            value: (rate::to_raw(r) as u256),
        }
    }

    public fun to_rate(dec: Decimal): Rate {
        assert!(dec.value <= (MAX_U128 as u256), ERR_DECIMAL_OVERFLOW);
        rate::from_raw((dec.value as u128))
    }

    public fun to_raw(dec: Decimal): u256 {
        dec.value
    }

    public fun mul_div(a: Decimal, b: Decimal, c: Decimal): Decimal {
        assert!(c.value > 0, ERR_DECIMAL_DIVISION_BY_ZERO);
        
        if (a.value > 0 && b.value > 0 && a.value > (MAX_U256 / b.value)) {
            let a_div_c = a.value / c.value;
            let result = a_div_c * b.value;
            assert!(result <= DECIMAL_MAX, ERR_DECIMAL_OVERFLOW);
            Decimal { value: result }
        } else {
            let result = a.value * b.value / c.value;
            assert!(result <= DECIMAL_MAX, ERR_DECIMAL_OVERFLOW);
            Decimal { value: result }
        }
    }

    public fun mul_div_by_64(a: Decimal, b: Decimal, c: u64): Decimal {
        assert!(c > 0, ERR_DECIMAL_DIVISION_BY_ZERO);

        mul_div(a, b, from_u64(c))
    }

    public fun ceil_u64(dec: Decimal): u64 {
        let result = ((WAD - 1 + dec.value) / WAD);
        assert!(result <= MAX_U64, ERR_DECIMAL_OVERFLOW);
        (result as u64)
    }

    public fun floor_u64(dec: Decimal): u64 {
        let result = (dec.value / WAD);
        assert!(result <= MAX_U64, ERR_DECIMAL_OVERFLOW);
        (result as u64)
    }

    public fun round_u64(dec: Decimal): u64 {
        let result = ((dec.value + HALF_WAD) / WAD);
        assert!(result <= MAX_U64, ERR_DECIMAL_OVERFLOW);
        (result as u64)
    }

    public fun truncate_decimal(value: Decimal): u64 {
        // decimal's precision is 18, we need to truncate it to 6
        let raw_value = to_raw(value);
        raw_value = raw_value / 1_000_000_000_000;
        assert!(raw_value <= (MAX_U64 as u256), ERR_DECIMAL_OVERFLOW);
        (raw_value as u64)
    }

    public fun is_zero(dec: &Decimal): bool {
        dec.value == 0
    }

    public fun is_one(dec: &Decimal): bool {
        dec.value == WAD
    }

    public fun eq(self: &Decimal, other: &Decimal): bool {
        self.value == other.value
    }

    public fun lt(self: &Decimal, other: &Decimal): bool {
        self.value < other.value
    }

    public fun le(self: &Decimal, other: &Decimal): bool {
        self.value <= other.value
    }

    public fun gt(self: &Decimal, other: &Decimal): bool {
        self.value > other.value
    }

    public fun ge(self: &Decimal, other: &Decimal): bool {
        self.value >= other.value
    }

    public fun diff(a: Decimal, b: Decimal): Decimal {
        let value = if (a.value > b.value) {
            a.value - b.value
        } else {
            b.value - a.value
        };
        Decimal { value }
    }

    public fun add(a: Decimal, b: Decimal): Decimal {
        let result = a.value + b.value;
        assert!(result <= DECIMAL_MAX, ERR_DECIMAL_OVERFLOW);
        Decimal { value: result }
    }

    public fun sub(a: Decimal, b: Decimal): Decimal {
        let result = a.value - b.value;
        assert!(result <= DECIMAL_MAX, ERR_DECIMAL_OVERFLOW);
        Decimal { value: result }
    }

    public fun mul(a: Decimal, b: Decimal): Decimal {
        let result = a.value * b.value / WAD;
        assert!(result <= DECIMAL_MAX, ERR_DECIMAL_OVERFLOW);
        Decimal { value: result }
    }

    public fun mul_with_u64(a: Decimal, b: u64): Decimal {
        let result = a.value * (b as u256);
        assert!(result <= DECIMAL_MAX, ERR_DECIMAL_OVERFLOW);
        Decimal { value: result }
    }

    public fun mul_with_rate(a: Decimal, b: Rate): Decimal {
        mul(a, from_rate(b))
    }

    public fun div(a: Decimal, b: Decimal): Decimal {
        assert!(b.value > 0, ERR_DECIMAL_DIVISION_BY_ZERO);
        let result = a.value * WAD / b.value;
        assert!(result <= DECIMAL_MAX, ERR_DECIMAL_OVERFLOW);
        Decimal { value: result }
    }

    public fun div_by_u64(a: Decimal, b: u64): Decimal {
        assert!(b > 0, ERR_DECIMAL_DIVISION_BY_ZERO);
        let result = a.value / (b as u256);
        Decimal { value: result }
    }

    public fun div_by_rate(a: Decimal, b: Rate): Decimal {
        div(a, from_rate(b))
    }

    /// Raise a Decimal to an unsigned integer exponent.
    /// Uses exponentiation by squaring: O(log exponent) multiplications.
    public fun pow_u64(base: Decimal, exponent: u64): Decimal {
        if (exponent == 0) {
            return one()
        };
        if (is_zero(&base)) {
            return zero()
        };

        let result = one();
        let b = base;
        let e = exponent;

        // Fast power loop without bitwise ops (works in all Move targets)
        while (e > 0) {
            if ((e % 2) == 1) {
                result = mul(result, b);
            };
            e = e / 2;
            if (e > 0) {
                b = mul(b, b);
            };
        };

        result
    }

    /// Raise a Decimal to a fractional exponent (represented as a Decimal).
    /// Uses linear interpolation between integer powers:
    ///   result = base^n + frac * (base^(n+1) - base^n)
    /// where n is the integer part and frac is the fractional part.
    ///
    /// Note: This is an approximation suitable for exponents in a reasonable range.
    /// For base values < 1, the result is interpolated downward.
    public fun pow_frac(base: Decimal, exponent: Decimal): Decimal {
        if (is_zero(&exponent)) {
            return one()
        };
        if (is_zero(&base)) {
            return zero()
        };

        let exponent_raw = to_raw(exponent);
        let exponent_int = ((exponent_raw / WAD) as u64);
        let exponent_frac = exponent_raw % WAD;

        // Compute base^exponent_int
        let base_powered = pow_u64(base, exponent_int);

        // For fractional exponent, interpolate: result = base^n + frac * (base^(n+1) - base^n)
        if (exponent_frac > 0) {
            let base_powered_next = pow_u64(base, exponent_int + 1);
            // For base < 1, base^(n+1) < base^n, so we need to handle both cases
            let (diff, subtract) = if (ge(&base_powered, &base_powered_next)) {
                (sub(base_powered, base_powered_next), true)
            } else {
                (sub(base_powered_next, base_powered), false)
            };
            let frac_decimal = from_raw(exponent_frac);
            let frac_contribution = mul(diff, frac_decimal);
            if (subtract) {
                sub(base_powered, frac_contribution)
            } else {
                add(base_powered, frac_contribution)
            }
        } else {
            base_powered
        }
    }
}
