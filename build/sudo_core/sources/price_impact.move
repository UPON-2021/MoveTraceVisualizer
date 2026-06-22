/// Price Impact Module
///
/// Implements a dynamic spread system based on Open Interest (OI) skew.
/// Larger positions on the crowded side get worse execution prices,
/// simulating orderbook-like slippage.
///
/// Formula:
///   this_util = (current_oi_this + position_size) / max_oi_this
///   opposite_util = current_oi_opposite / max_oi_opposite
///   skew_ratio = clamp(this_util - opposite_util, 0, 1)
///   dynamic_spread = max_dynamic_spread * (skew_ratio ^ impact_exponent)
///   total_spread = min(base_spread + dynamic_spread, max_total_spread)
///
/// Direction Logic:
///   Open Long  -> Price INCREASES (pay more)
///   Open Short -> Price DECREASES (receive less)
///   Close Long -> Price DECREASES (receive less)
///   Close Short -> Price INCREASES (pay more)

module sudo_core::price_impact {
    use sui::object::{Self, UID};
    use sui::tx_context::TxContext;

    use sudo_core::rate::{Self, Rate};
    use sudo_core::decimal::{Self, Decimal};
    use sudo_core::agg_price::{Self, AggPrice, AggPriceConfig};

    friend sudo_core::market;

    // === Errors ===
    const ERR_INVALID_CONFIG: u64 = 601;
    const ERR_BASE_EXCEEDS_MAX: u64 = 602;
    const ERR_EXPONENT_OUT_OF_RANGE: u64 = 603;
    const ERR_SPREAD_EXCEEDS_CAP: u64 = 604;

    // === Constants ===

    // Hard cap: 10% maximum spread (1e17 = 10% in Rate, where 1e18 = 100%)
    const MAX_SPREAD_CAP: u128 = 100_000_000_000_000_000;

    // Minimum exponent: 1.0 (linear)
    const MIN_EXPONENT_RAW: u256 = 1_000_000_000_000_000_000;

    // Maximum exponent: 3.0 (cubic)
    const MAX_EXPONENT_RAW: u256 = 3_000_000_000_000_000_000;

    // === Structs ===

    /// Configuration for price impact on a symbol (applies to both long and short).
    /// Stored as dynamic object field keyed by PriceImpactConfigKey<I>.
    struct PriceImpactConfig has key, store {
        id: UID,
        /// Whether price impact is enabled for this symbol
        enabled: bool,
        /// Base spread applied to all trades (e.g., 0.1% = 1e15 raw, where 1e18 = 100%)
        base_spread_rate: Rate,
        /// Maximum additional dynamic spread based on OI skew
        max_dynamic_spread_rate: Rate,
        /// Cap for total spread (base + dynamic)
        max_total_spread_rate: Rate,
        /// Exponent for spread curve (1.0=linear, 2.0=quadratic)
        /// Stored as Decimal with 18 decimals precision
        impact_exponent: Decimal,
        /// Maximum OI for long side used in skew calculation
        /// If zero, falls back to max_opening_size from SymbolConfig
        max_oi_long: Decimal,
        /// Maximum OI for short side used in skew calculation
        /// If zero, falls back to max_opening_size from SymbolConfig
        max_oi_short: Decimal,
        /// Reference position size for size scaling.
        /// If zero, size scaling is disabled.
        reference_size: Decimal,
    }

    /// Key for storing PriceImpactConfig as dynamic object field.
    /// I = Index coin type (one config per symbol, applies to both directions)
    struct PriceImpactConfigKey<phantom I> has copy, drop, store {}

    // === Public Functions ===

    /// Creates a new PriceImpactConfig with validation.
    public fun new_price_impact_config(
        ctx: &mut TxContext,
        enabled: bool,
        base_spread_rate: u128,
        max_dynamic_spread_rate: u128,
        max_total_spread_rate: u128,
        impact_exponent: u256,
        max_oi_long: u256,
        max_oi_short: u256,
        reference_size: u256,
    ): PriceImpactConfig {
        let base_spread = rate::from_raw(base_spread_rate);
        let max_dynamic = rate::from_raw(max_dynamic_spread_rate);
        let max_total = rate::from_raw(max_total_spread_rate);
        let exponent = decimal::from_raw(impact_exponent);
        let max_oi_long_decimal = decimal::from_raw(max_oi_long);
        let max_oi_short_decimal = decimal::from_raw(max_oi_short);
        let reference_size_decimal = decimal::from_raw(reference_size);

        // Validate: max_total >= base_spread
        assert!(rate::ge(&max_total, &base_spread), ERR_BASE_EXCEEDS_MAX);

        // Validate: max_total <= hard cap (10%)
        assert!(max_total_spread_rate <= MAX_SPREAD_CAP, ERR_SPREAD_EXCEEDS_CAP);

        // Validate: exponent in range [1.0, 3.0]
        assert!(
            impact_exponent >= MIN_EXPONENT_RAW && impact_exponent <= MAX_EXPONENT_RAW,
            ERR_EXPONENT_OUT_OF_RANGE
        );

        PriceImpactConfig {
            id: object::new(ctx),
            enabled,
            base_spread_rate: base_spread,
            max_dynamic_spread_rate: max_dynamic,
            max_total_spread_rate: max_total,
            impact_exponent: exponent,
            max_oi_long: max_oi_long_decimal,
            max_oi_short: max_oi_short_decimal,
            reference_size: reference_size_decimal,
        }
    }

    /// Returns a new key for storing price impact config.
    public fun new_config_key<I>(): PriceImpactConfigKey<I> {
        PriceImpactConfigKey<I> {}
    }

    /// Computes the spread rate based on OI skew between long and short sides.
    ///
    /// Arguments:
    /// - config: The price impact configuration
    /// - current_oi_this_side: Current OI on the side being traded
    /// - new_position_size: Size of the new position in value terms
    /// - current_oi_opposite: Current OI on the opposite side
    /// - max_oi_this_side: Maximum OI for this side (from config or SymbolConfig)
    /// - max_oi_opposite: Maximum OI for opposite side (from config or SymbolConfig)
    ///
    /// Returns: Total spread rate to apply
    public fun compute_spread_rate(
        config: &PriceImpactConfig,
        current_oi_this_side: Decimal,
        new_position_size: Decimal,
        current_oi_opposite: Decimal,
        max_oi_this_side: Decimal,
        max_oi_opposite: Decimal,
    ): Rate {
        // If not enabled, return zero spread
        if (!config.enabled) {
            return rate::zero()
        };

        // If max_oi_this_side is zero, return base spread only (cannot compute utilization)
        if (decimal::is_zero(&max_oi_this_side)) {
            return config.base_spread_rate
        };

        // Calculate this side utilization: (current_oi + new_position) / max_oi
        let total_oi_this = decimal::add(current_oi_this_side, new_position_size);
        let this_util = if (decimal::ge(&total_oi_this, &max_oi_this_side)) {
            decimal::one()
        } else {
            decimal::div(total_oi_this, max_oi_this_side)
        };

        // Calculate opposite side utilization: current_oi / max_oi
        let opposite_util = if (decimal::is_zero(&max_oi_opposite)) {
            decimal::zero() // No max OI set for opposite, treat as 0 utilization
        } else if (decimal::ge(&current_oi_opposite, &max_oi_opposite)) {
            decimal::one()
        } else {
            decimal::div(current_oi_opposite, max_oi_opposite)
        };

        // Calculate skew_ratio = this_util - opposite_util, clamped to [0, 1]
        // Positive when this side is more utilized (crowded), which increases spread
        let skew_ratio = if (decimal::ge(&opposite_util, &this_util)) {
            decimal::zero() // No penalty when opposite side is more crowded
        } else {
            let diff = decimal::sub(this_util, opposite_util);
            if (decimal::gt(&diff, &decimal::one())) {
                decimal::one() // Cap at 1.0
            } else {
                diff
            }
        };

        // Calculate dynamic_spread = max_dynamic * (skew_ratio ^ exponent)
        let final_ratio = decimal::pow_frac(skew_ratio, config.impact_exponent);

        // dynamic_spread = max_dynamic_spread * final_ratio
        let dynamic_spread = decimal::mul_with_rate(final_ratio, config.max_dynamic_spread_rate);
        let dynamic_spread_rate = decimal::to_rate(dynamic_spread);

        // total_spread = base_spread + dynamic_spread
        let total_spread = rate::add(config.base_spread_rate, dynamic_spread_rate);

        // Cap at max_total_spread
        if (rate::gt(&total_spread, &config.max_total_spread_rate)) {
            config.max_total_spread_rate
        } else {
            total_spread
        }
    }

    /// Computes the average value of max_dynamic * s^n over the interval [s1, s2].
    /// Uses the integral formula: average = max_dynamic * (s2^(n+1) - s1^(n+1)) / ((n+1) * (s2 - s1))
    ///
    /// Edge cases:
    /// - s1 == s2: returns point evaluation max_dynamic * s1^n
    /// - Division by zero: returns zero
    fun compute_integral_average(
        max_dynamic: Rate,
        s1: Decimal,
        s2: Decimal,
        exponent: Decimal,
    ): Rate {
        // If s1 == s2, return point evaluation
        if (decimal::eq(&s1, &s2)) {
            let point_value = decimal::pow_frac(s1, exponent);
            let result = decimal::mul_with_rate(point_value, max_dynamic);
            return decimal::to_rate(result)
        };

        // Compute n + 1
        let n_plus_1 = decimal::add(exponent, decimal::one());

        // Compute s2^(n+1) and s1^(n+1)
        let s2_pow = decimal::pow_frac(s2, n_plus_1);
        let s1_pow = decimal::pow_frac(s1, n_plus_1);

        // Compute numerator: s2^(n+1) - s1^(n+1)
        // Note: s2 should be >= s1 in our use case (final skew >= initial skew)
        let numerator = if (decimal::ge(&s2_pow, &s1_pow)) {
            decimal::sub(s2_pow, s1_pow)
        } else {
            decimal::sub(s1_pow, s2_pow)
        };

        // Compute denominator: (n+1) * (s2 - s1)
        let s_diff = if (decimal::ge(&s2, &s1)) {
            decimal::sub(s2, s1)
        } else {
            decimal::sub(s1, s2)
        };
        let denominator = decimal::mul(n_plus_1, s_diff);

        // Avoid division by zero
        if (decimal::is_zero(&denominator)) {
            return rate::zero()
        };

        // Compute average ratio: numerator / denominator
        let avg_ratio = decimal::div(numerator, denominator);

        // Multiply by max_dynamic
        let result = decimal::mul_with_rate(avg_ratio, max_dynamic);
        decimal::to_rate(result)
    }

    /// Computes the size factor multiplier based on position size.
    /// Formula: size_factor = 1 + min(1, position_size / reference_size)
    ///
    /// Returns 1.0 (no scaling) if reference_size is zero (disabled).
    fun compute_size_factor(
        position_size: Decimal,
        reference_size: Decimal,
    ): Decimal {
        // If reference_size is zero, size scaling is disabled
        if (decimal::is_zero(&reference_size)) {
            return decimal::one()
        };

        // Compute position_size / reference_size
        let ratio = decimal::div(position_size, reference_size);

        // Cap at 1.0
        let capped_ratio = if (decimal::gt(&ratio, &decimal::one())) {
            decimal::one()
        } else {
            ratio
        };

        // Return 1 + capped_ratio
        decimal::add(decimal::one(), capped_ratio)
    }

    /// Computes the average spread rate over the trade path with size scaling.
    ///
    /// This function integrates the spread over the utilization change rather than
    /// using the final-state spread, and applies a size-based multiplier to the
    /// dynamic spread component.
    ///
    /// Arguments:
    /// - config: The price impact configuration
    /// - current_oi_this_side: Current OI on the side being traded
    /// - new_position_size: Size of the new position in value terms
    /// - current_oi_opposite: Current OI on the opposite side
    /// - max_oi_this_side: Maximum OI for this side (from config or SymbolConfig)
    /// - max_oi_opposite: Maximum OI for opposite side (from config or SymbolConfig)
    ///
    /// Returns: Total spread rate to apply
    public fun compute_average_spread_rate(
        config: &PriceImpactConfig,
        current_oi_this_side: Decimal,
        new_position_size: Decimal,
        current_oi_opposite: Decimal,
        max_oi_this_side: Decimal,
        max_oi_opposite: Decimal,
    ): Rate {
        // If not enabled, return zero spread
        if (!config.enabled) {
            return rate::zero()
        };

        // If max_oi_this_side is zero, return base spread only (cannot compute utilization)
        if (decimal::is_zero(&max_oi_this_side)) {
            return config.base_spread_rate
        };

        // Calculate opposite side utilization (constant throughout the trade)
        let opposite_util = if (decimal::is_zero(&max_oi_opposite)) {
            decimal::zero()
        } else if (decimal::ge(&current_oi_opposite, &max_oi_opposite)) {
            decimal::one()
        } else {
            decimal::div(current_oi_opposite, max_oi_opposite)
        };

        // Calculate start utilization: current_oi / max_oi
        let start_util = if (decimal::ge(&current_oi_this_side, &max_oi_this_side)) {
            decimal::one()
        } else {
            decimal::div(current_oi_this_side, max_oi_this_side)
        };

        // Calculate end utilization: (current_oi + new_position) / max_oi
        let total_oi_this = decimal::add(current_oi_this_side, new_position_size);
        let end_util = if (decimal::ge(&total_oi_this, &max_oi_this_side)) {
            decimal::one()
        } else {
            decimal::div(total_oi_this, max_oi_this_side)
        };

        // Calculate start skew: max(0, start_util - opposite_util)
        let start_skew = if (decimal::ge(&opposite_util, &start_util)) {
            decimal::zero()
        } else {
            let diff = decimal::sub(start_util, opposite_util);
            if (decimal::gt(&diff, &decimal::one())) {
                decimal::one()
            } else {
                diff
            }
        };

        // Calculate end skew: max(0, end_util - opposite_util)
        let end_skew = if (decimal::ge(&opposite_util, &end_util)) {
            decimal::zero()
        } else {
            let diff = decimal::sub(end_util, opposite_util);
            if (decimal::gt(&diff, &decimal::one())) {
                decimal::one()
            } else {
                diff
            }
        };

        // Compute average dynamic spread via integral
        let avg_dynamic_rate = compute_integral_average(
            config.max_dynamic_spread_rate,
            start_skew,
            end_skew,
            config.impact_exponent,
        );

        // Apply size scaling factor to dynamic spread
        let size_factor = compute_size_factor(new_position_size, config.reference_size);
        let scaled_dynamic = decimal::mul_with_rate(size_factor, avg_dynamic_rate);
        let scaled_dynamic_rate = decimal::to_rate(scaled_dynamic);

        // total_spread = base_spread + scaled_dynamic
        let total_spread = rate::add(config.base_spread_rate, scaled_dynamic_rate);

        // Cap at max_total_spread
        if (rate::gt(&total_spread, &config.max_total_spread_rate)) {
            config.max_total_spread_rate
        } else {
            total_spread
        }
    }

    /// Applies price impact to an AggPrice.
    ///
    /// Arguments:
    /// - price_config: AggPriceConfig for creating the new AggPrice
    /// - original_price: The original price Decimal
    /// - spread_rate: The spread rate to apply
    /// - is_long: Whether this is a long position
    /// - is_opening: Whether this is opening (true) or closing (false)
    ///
    /// Returns: Adjusted AggPrice with spread applied
    ///
    /// Direction logic:
    /// - Open Long: increase price (worse for buyer)
    /// - Open Short: decrease price (worse for seller)
    /// - Close Long: decrease price (worse for seller)
    /// - Close Short: increase price (worse for buyer)
    public fun apply_price_impact(
        price_config: &AggPriceConfig,
        original_price: Decimal,
        spread_rate: Rate,
        is_long: bool,
        is_opening: bool,
    ): AggPrice {
        // If spread is zero, return original price
        if (rate::is_zero(&spread_rate)) {
            return agg_price::from_price(price_config, original_price)
        };

        // Determine if we should increase or decrease price
        // Open Long or Close Short -> increase price
        // Open Short or Close Long -> decrease price
        let increase_price = (is_long && is_opening) || (!is_long && !is_opening);

        // Calculate spread amount: price * spread_rate
        let spread_amount = decimal::mul_with_rate(original_price, spread_rate);

        // Apply spread
        let adjusted_price = if (increase_price) {
            decimal::add(original_price, spread_amount)
        } else {
            // Ensure we don't go negative
            if (decimal::gt(&spread_amount, &original_price)) {
                decimal::zero()
            } else {
                decimal::sub(original_price, spread_amount)
            }
        };

        agg_price::from_price(price_config, adjusted_price)
    }

    // === Config Accessors ===

    public fun is_enabled(config: &PriceImpactConfig): bool {
        config.enabled
    }

    public fun base_spread_rate(config: &PriceImpactConfig): Rate {
        config.base_spread_rate
    }

    public fun max_dynamic_spread_rate(config: &PriceImpactConfig): Rate {
        config.max_dynamic_spread_rate
    }

    public fun max_total_spread_rate(config: &PriceImpactConfig): Rate {
        config.max_total_spread_rate
    }

    public fun impact_exponent(config: &PriceImpactConfig): Decimal {
        config.impact_exponent
    }

    public fun max_oi_long(config: &PriceImpactConfig): Decimal {
        config.max_oi_long
    }

    public fun max_oi_short(config: &PriceImpactConfig): Decimal {
        config.max_oi_short
    }

    public fun reference_size(config: &PriceImpactConfig): Decimal {
        config.reference_size
    }

    // === Config Mutators (friend-only) ===

    public(friend) fun set_enabled(config: &mut PriceImpactConfig, enabled: bool) {
        config.enabled = enabled;
    }

    public(friend) fun update_config(
        config: &mut PriceImpactConfig,
        base_spread_rate: u128,
        max_dynamic_spread_rate: u128,
        max_total_spread_rate: u128,
        impact_exponent: u256,
        max_oi_long: u256,
        max_oi_short: u256,
        reference_size: u256,
    ) {
        let base_spread = rate::from_raw(base_spread_rate);
        let max_dynamic = rate::from_raw(max_dynamic_spread_rate);
        let max_total = rate::from_raw(max_total_spread_rate);
        let exponent = decimal::from_raw(impact_exponent);
        let max_oi_long_decimal = decimal::from_raw(max_oi_long);
        let max_oi_short_decimal = decimal::from_raw(max_oi_short);
        let reference_size_decimal = decimal::from_raw(reference_size);

        // Validate: max_total >= base_spread
        assert!(rate::ge(&max_total, &base_spread), ERR_BASE_EXCEEDS_MAX);

        // Validate: max_total <= hard cap (10%)
        assert!(max_total_spread_rate <= MAX_SPREAD_CAP, ERR_SPREAD_EXCEEDS_CAP);

        // Validate: exponent in range [1.0, 3.0]
        assert!(
            impact_exponent >= MIN_EXPONENT_RAW && impact_exponent <= MAX_EXPONENT_RAW,
            ERR_EXPONENT_OUT_OF_RANGE
        );

        config.base_spread_rate = base_spread;
        config.max_dynamic_spread_rate = max_dynamic;
        config.max_total_spread_rate = max_total;
        config.impact_exponent = exponent;
        config.max_oi_long = max_oi_long_decimal;
        config.max_oi_short = max_oi_short_decimal;
        config.reference_size = reference_size_decimal;
    }

    // === Test Functions ===

    #[test_only]
    public fun test_price_impact_config(
        ctx: &mut TxContext,
        enabled: bool,
        base_spread_rate: u128,
        max_dynamic_spread_rate: u128,
        max_total_spread_rate: u128,
        impact_exponent: u256,
        max_oi_long: u256,
        max_oi_short: u256,
        reference_size: u256,
    ): PriceImpactConfig {
        new_price_impact_config(
            ctx,
            enabled,
            base_spread_rate,
            max_dynamic_spread_rate,
            max_total_spread_rate,
            impact_exponent,
            max_oi_long,
            max_oi_short,
            reference_size,
        )
    }

    #[test_only]
    public fun destroy_for_testing(config: PriceImpactConfig) {
        let PriceImpactConfig {
            id,
            enabled: _,
            base_spread_rate: _,
            max_dynamic_spread_rate: _,
            max_total_spread_rate: _,
            impact_exponent: _,
            max_oi_long: _,
            max_oi_short: _,
            reference_size: _,
        } = config;
        object::delete(id);
    }
}
