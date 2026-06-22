
module sudo_core::sdecimal {
    use sudo_core::rate::Rate;
    use sudo_core::srate::{Self, SRate};
    use sudo_core::decimal::{Self, Decimal};

    struct SDecimal has copy, drop, store {
        is_positive: bool,
        value: Decimal,
    }

    public fun is_zero(self: &SDecimal): bool {
        decimal::is_zero(&self.value)
    }

    public fun is_positive(self: &SDecimal): bool {
        self.is_positive
    }

    public fun eq(self: &SDecimal, other: &SDecimal): bool {
        if (decimal::eq(&self.value, &other.value)) {
            if (is_zero(self)) {
                true
            } else {
                self.is_positive == other.is_positive
            }
        } else {
            false
        }
    }

    public fun value(self: &SDecimal): Decimal {
        self.value
    }

    public fun zero(): SDecimal {
        SDecimal {
            is_positive: true,
            value: decimal::zero(),
        }
    }

    public fun one(): SDecimal {
        SDecimal {
            is_positive: true,
            value: decimal::one(),
        }
    }

    public fun from_decimal(is_positive: bool, value: Decimal): SDecimal {
        SDecimal { is_positive, value }
    }

    public fun from_srate(srate: SRate): SDecimal {
        SDecimal {
            is_positive: srate::is_positive(&srate),
            value: decimal::from_rate(srate::value(&srate)),
        }
    }

    public fun to_srate(self: SDecimal): SRate {
        srate::from_rate(
            self.is_positive,
            decimal::to_rate(self.value),
        )
    }

    public fun add_with_decimal(a: SDecimal, b: Decimal): SDecimal {
        if (is_zero(&a)) {
            return from_decimal(true, b)
        };

        let (is_positive, value) = if (a.is_positive) {
            (true, decimal::add(a.value, b))
        } else {
            if (decimal::gt(&a.value, &b)) {
                (false, decimal::sub(a.value, b))
            } else {
                (true, decimal::sub(b, a.value))
            }
        };
        SDecimal { is_positive, value }
    }

    public fun sub_with_decimal(a: SDecimal, b: Decimal): SDecimal {
        if (is_zero(&a)) {
            return from_decimal(false, b)
        };

        let (is_positive, value) = if (a.is_positive) {
            if (decimal::gt(&a.value, &b)) {
                (true, decimal::sub(a.value, b))
            } else {
                (false, decimal::sub(b, a.value))
            }
        } else {
            (false, decimal::add(a.value, b))
        };
        SDecimal { is_positive, value }
    }

    public fun add(a: SDecimal, b: SDecimal): SDecimal {
        if (is_zero(&a)) {
            return b
        };
        if (is_zero(&b)) {
            return a
        };

        let (is_positive, value) = if (a.is_positive == b.is_positive) {
            (a.is_positive, decimal::add(a.value, b.value))
        } else {
            if (decimal::gt(&a.value, &b.value)) {
                (a.is_positive, decimal::sub(a.value, b.value))
            } else {
                (b.is_positive, decimal::sub(b.value, a.value))
            }
        };
        SDecimal { is_positive, value }
    }

    public fun sub(a: SDecimal, b: SDecimal): SDecimal {
        if (is_zero(&a)) {
            return from_decimal(!b.is_positive, b.value)
        };
        if (is_zero(&b)) {
            return a
        };

        let (is_positive, value) = if (a.is_positive != b.is_positive) {
            (a.is_positive, decimal::add(a.value, b.value))
        } else {
            if (decimal::gt(&a.value, &b.value)) {
                (a.is_positive, decimal::sub(a.value, b.value))
            } else {
                (!a.is_positive, decimal::sub(b.value, a.value))
            }
        };
        SDecimal { is_positive, value }
    }

    public fun mul_with_u64(a: SDecimal, b: u64): SDecimal {
        SDecimal {
            is_positive: a.is_positive,
            value: decimal::mul_with_u64(a.value, b),
        }
    }

    public fun mul_with_rate(a: SDecimal, b: Rate): SDecimal {
        SDecimal {
            is_positive: a.is_positive,
            value: decimal::mul_with_rate(a.value, b),
        }
    }

    public fun mul_with_decimal(a: SDecimal, b: Decimal): SDecimal {
        SDecimal {
            is_positive: a.is_positive,
            value: decimal::mul(a.value, b),
        }
    }

    public fun mul_with_srate(a: SDecimal, b: SRate): SDecimal {
        SDecimal {
            is_positive: a.is_positive == srate::is_positive(&b),
            value: decimal::mul_with_rate(a.value, srate::value(&b)),
        }
    }

    public fun mul(a: SDecimal, b: SDecimal): SDecimal {
        SDecimal {
            is_positive: a.is_positive == b.is_positive,
            value: decimal::mul(a.value, b.value),
        }
    }

    public fun div_by_u64(a: SDecimal, b: u64): SDecimal {
        SDecimal {
            is_positive: a.is_positive,
            value: decimal::div_by_u64(a.value, b),
        }
    }

    public fun div_by_rate(a: SDecimal, b: Rate): SDecimal {
        SDecimal {
            is_positive: a.is_positive,
            value: decimal::div_by_rate(a.value, b),
        }
    }

    public fun div_by_srate(a: SDecimal, b: SRate): SDecimal {
        SDecimal {
            is_positive: a.is_positive == srate::is_positive(&b),
            value: decimal::div_by_rate(a.value, srate::value(&b)),
        }
    }

    public fun div_by_decimal(a: SDecimal, b: Decimal): SDecimal {
        SDecimal {
            is_positive: a.is_positive,
            value: decimal::div(a.value, b),
        }
    }

    public fun div(a: SDecimal, b: SDecimal): SDecimal {
        SDecimal {
            is_positive: a.is_positive == b.is_positive,
            value: decimal::div(a.value, b.value),
        }
    }

    /// Raise a Decimal to an unsigned integer exponent.
    /// Uses exponentiation by squaring: O(log exponent) multiplications.
    public fun pow_u64(base: SDecimal, exponent: u64): SDecimal {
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
}

