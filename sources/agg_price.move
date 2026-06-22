
module sudo_core::agg_price {
    use sui::math::pow;
    use sui::object::{Self, ID};
    use sui::coin::{Self, CoinMetadata};
    use sui::coin_registry::{Self, Currency};

    use pyth::pyth::get_price_unsafe;
    use pyth::i64::{Self as pyth_i64};
    use pyth::price::{Self as pyth_price};
    use pyth::price_info::{PriceInfoObject as PythFeeder};

    use pyth_v1::pyth::get_price_unsafe as get_price_unsafe_v1;
    use pyth_v1::i64::{Self as pyth_i64_v1};
    use pyth_v1::price::{Self as pyth_price_v1, Price as PythPriceV1};
    use pyth_v1::price_info::{Self as pyth_price_info_v1, PriceInfoObject as PythFeederV1};
    use pyth_v1::price_feed::{Self as pyth_price_feed_v1};

    use zo_oracle::core::{Self as oracle_core, NormalizedPrice};
    use zo_oracle::zo_i64::{Self as zo_i64};

    use sudo_core::decimal::{Self, Decimal};
    use sudo_core::rate::{Self, Rate};

    friend sudo_core::market;

    struct AggPrice has drop, store {
        price: Decimal,
        precision: u64,
    }

    struct AggPriceConfig has store {
        max_interval: u64,
        max_confidence: u64,
        precision: u64,
        feeder: ID,
    }

    const ERR_INVALID_PRICE_FEEDER: u64 = 1;
    const ERR_PRICE_STALED: u64 = 2;
    const ERR_EXCEED_PRICE_CONFIDENCE: u64 = 3;
    const ERR_INVALID_PRICE_VALUE: u64 = 4;
    const ERR_INVALID_PRICE_CONFIDENCE: u64 = 5;

    public(friend) fun new_agg_price_config_v1_1<T>(
        max_interval: u64,
        max_confidence: u64,
        coin_metadata: &CoinMetadata<T>,
        feeder: &PythFeederV1,
    ): AggPriceConfig {
        AggPriceConfig {
            max_interval,
            max_confidence,
            precision: pow(10, coin::get_decimals(coin_metadata)),
            feeder: object::id(feeder),
        }
    }

    public(friend) fun new_agg_price_config_v1_1_from_currency<T>(
        max_interval: u64,
        max_confidence: u64,
        currency: &Currency<T>,
        feeder: &PythFeederV1,
    ): AggPriceConfig {
        AggPriceConfig {
            max_interval,
            max_confidence,
            precision: std::u64::pow(10, coin_registry::decimals<T>(currency)),
            feeder: object::id(feeder),
        }
    }

    public(friend) fun use_price_config(
        agg_price_config: AggPriceConfig
    ) {
        // this method simply uses price config and ignores values
        let AggPriceConfig {
            max_interval: _,
            max_confidence: _,
            precision: _,
            feeder: _,
        } = agg_price_config;
    }

    public(friend) fun update_agg_price_config_feeder(
        config: &mut AggPriceConfig,
        feeder: &PythFeederV1,
    ) {
        config.feeder = object::id(feeder);
    }

    public fun from_price(config: &AggPriceConfig, price: Decimal): AggPrice {
        AggPrice { price, precision: config.precision }
    }

    public fun parse_pyth_feeder(
        config: &AggPriceConfig,
        feeder: &PythFeeder,
        timestamp: u64,
    ): AggPrice {
        abort(0)
    }

    public fun parse_pyth_feeder_v1_1(
        config: &AggPriceConfig,
        feeder: &PythFeederV1,
        timestamp: u64,
    ): AggPrice {
        assert!(object::id(feeder) == config.feeder, ERR_INVALID_PRICE_FEEDER);

        let price = get_price_unsafe_v1(feeder);
        let price_time_diff = get_abs_diff(pyth_price_v1::get_timestamp(&price), timestamp);
        assert!(
            price_time_diff <= config.max_interval,
            ERR_PRICE_STALED,
        );
        assert!(
            pyth_price_v1::get_conf(&price) <= config.max_confidence,
            ERR_EXCEED_PRICE_CONFIDENCE,
        );

        let value = pyth_price_v1::get_price(&price);
        // price can not be negative
        let value = pyth_i64_v1::get_magnitude_if_positive(&value);
        // price can not be zero
        assert!(value > 0, ERR_INVALID_PRICE_VALUE);

        let exp = pyth_price_v1::get_expo(&price);
        let price = if (pyth_i64_v1::get_is_negative(&exp)) {
            let exp = pyth_i64_v1::get_magnitude_if_negative(&exp);
            decimal::div_by_u64(decimal::from_u64(value), pow(10, (exp as u8)))
        } else {
            let exp = pyth_i64_v1::get_magnitude_if_positive(&exp);
            decimal::mul_with_u64(decimal::from_u64(value), pow(10, (exp as u8)))
        };

        AggPrice { price, precision: config.precision}
    }


    public fun parse_pyth_feeder_with_trading_price_config_v1_1(
        config: &AggPriceConfig,
        feeder: &PythFeederV1,
        timestamp: u64,
        max_interval: u64,
        max_confidence: u64,
        use_confidence_adjusted_price: bool,
        confidence_adjust_percentage: Decimal,
        adjust_down: bool,
    ): AggPrice {
        assert!(object::id(feeder) == config.feeder, ERR_INVALID_PRICE_FEEDER);

        let price = get_price_unsafe_v1(feeder);
        assert!(
            pyth_price_v1::get_timestamp(&price) + max_interval >= timestamp,
            ERR_PRICE_STALED,
        );
        assert!(
            pyth_price_v1::get_conf(&price) <= max_confidence,
            ERR_EXCEED_PRICE_CONFIDENCE,
        );

        let value = pyth_price_v1::get_price(&price);
        let conf_value = pyth_price_v1::get_conf(&price);
        let value = pyth_i64_v1::get_magnitude_if_positive(&value);
        assert!(value > 0, ERR_INVALID_PRICE_VALUE);
        // when adjusting down we must ensure adjusted conf < value
        // compute adjusted confidence: conf_adj = conf_value * percentage
        let conf_adj = decimal::mul(decimal::from_u64(conf_value), confidence_adjust_percentage);
        assert!(decimal::gt(&decimal::from_u64(value), &conf_adj), ERR_INVALID_PRICE_CONFIDENCE);
        let exp = pyth_price_v1::get_expo(&price);
        let price = if (pyth_i64_v1::get_is_negative(&exp)) {
            let exp = pyth_i64_v1::get_magnitude_if_negative(&exp);
            if (use_confidence_adjusted_price) {
                if (adjust_down) {
                    decimal::div_by_u64(
                        decimal::sub(decimal::from_u64(value), conf_adj),
                        std::u64::pow(10, (exp as u8))
                    )
                } else {
                    decimal::div_by_u64(
                        decimal::add(decimal::from_u64(value), conf_adj),
                        std::u64::pow(10, (exp as u8))
                    )
                }
            } else {
                decimal::div_by_u64(decimal::from_u64(value), std::u64::pow(10, (exp as u8)))
            }
        } else {
            let exp = pyth_i64_v1::get_magnitude_if_positive(&exp);
            if (use_confidence_adjusted_price) {
                if (adjust_down) {
                    decimal::mul_with_u64(
                        decimal::sub(decimal::from_u64(value), conf_adj),
                        std::u64::pow(10, (exp as u8))
                    )
                } else {
                    decimal::mul_with_u64(
                        decimal::add(decimal::from_u64(value), conf_adj),
                        std::u64::pow(10, (exp as u8))
                    )
                }
            } else {
                decimal::mul_with_u64(decimal::from_u64(value), std::u64::pow(10, (exp as u8)))
            }
        };

        AggPrice { price, precision: config.precision}
    }

    /// Parse a NormalizedPrice from zo-oracle into an AggPrice.
    /// Validates confidence against config max_confidence.
    /// Staleness must be enforced by the caller before obtaining the NormalizedPrice
    /// (e.g. via oracle_adapter::get_validated_price).
    public fun from_normalized_price(
        config: &AggPriceConfig,
        normalized_price: &NormalizedPrice,
    ): AggPrice {
        let value = oracle_core::price(normalized_price);
        assert!(value > 0, ERR_INVALID_PRICE_VALUE);

        // Validate confidence against config max_confidence
        let conf_value = oracle_core::conf(normalized_price);
        assert!(conf_value <= config.max_confidence, ERR_EXCEED_PRICE_CONFIDENCE);

        let expo = oracle_core::expo(normalized_price);
        let price = if (zo_i64::get_is_negative(&expo)) {
            let exp = zo_i64::get_magnitude_if_negative(&expo);
            decimal::div_by_u64(
                decimal::from_u128(value),
                std::u64::pow(10, (exp as u8))
            )
        } else {
            let exp = zo_i64::get_magnitude_if_positive(&expo);
            decimal::mul_with_u64(
                decimal::from_u128(value),
                std::u64::pow(10, (exp as u8))
            )
        };

        AggPrice { price, precision: config.precision }
    }

    /// Parse a NormalizedPrice from zo-oracle into an AggPrice with trading price config.
    /// Applies confidence adjustment similar to parse_pyth_feeder_with_trading_price_config.
    /// Validates confidence against max_confidence parameter.
    public fun from_normalized_price_with_trading_price_config(
        config: &AggPriceConfig,
        normalized_price: &NormalizedPrice,
        max_confidence: u64,
        use_confidence_adjusted_price: bool,
        confidence_adjust_percentage: Decimal,
        adjust_down: bool,
    ): AggPrice {
        let value = oracle_core::price(normalized_price);
        let conf_value = oracle_core::conf(normalized_price);
        assert!(value > 0, ERR_INVALID_PRICE_VALUE);

        // Validate confidence against max_confidence (same as parse_pyth_feeder_with_trading_price_config)
        assert!(conf_value <= max_confidence, ERR_EXCEED_PRICE_CONFIDENCE);

        // compute adjusted confidence: conf_adj = conf_value * percentage
        let conf_adj = decimal::mul(decimal::from_u64(conf_value), confidence_adjust_percentage);
        // when adjusting down we must ensure adjusted conf < value
        assert!(decimal::gt(&decimal::from_u128(value), &conf_adj), ERR_INVALID_PRICE_CONFIDENCE);

        let expo = oracle_core::expo(normalized_price);
        let price = if (zo_i64::get_is_negative(&expo)) {
            let exp = zo_i64::get_magnitude_if_negative(&expo);
            if (use_confidence_adjusted_price) {
                if (adjust_down) {
                    decimal::div_by_u64(
                        decimal::sub(decimal::from_u128(value), conf_adj),
                        std::u64::pow(10, (exp as u8))
                    )
                } else {
                    decimal::div_by_u64(
                        decimal::add(decimal::from_u128(value), conf_adj),
                        std::u64::pow(10, (exp as u8))
                    )
                }
            } else {
                decimal::div_by_u64(decimal::from_u128(value), std::u64::pow(10, (exp as u8)))
            }
        } else {
            let exp = zo_i64::get_magnitude_if_positive(&expo);
            if (use_confidence_adjusted_price) {
                if (adjust_down) {
                    decimal::mul_with_u64(
                        decimal::sub(decimal::from_u128(value), conf_adj),
                        std::u64::pow(10, (exp as u8))
                    )
                } else {
                    decimal::mul_with_u64(
                        decimal::add(decimal::from_u128(value), conf_adj),
                        std::u64::pow(10, (exp as u8))
                    )
                }
            } else {
                decimal::mul_with_u64(decimal::from_u128(value), std::u64::pow(10, (exp as u8)))
            }
        };

        AggPrice { price, precision: config.precision }
    }

    fun get_ema_price_from_feeder_v1(feeder: &PythFeederV1): PythPriceV1 {
        let price_info = pyth_price_info_v1::get_price_info_from_price_info_object(feeder);
        pyth_price_feed_v1::get_ema_price(pyth_price_info_v1::get_price_feed(&price_info))
    }

    /// Returns |spot - ema| / ema as a Rate (WAD = 1e18 scaled).
    /// Spot and EMA from the same Pyth feed share the same exponent, so it cancels
    /// and we can compare raw price magnitudes directly without scaling.
    public fun compute_ema_divergence_rate_v1(feeder: &PythFeederV1): Rate {
        let spot = get_price_unsafe_v1(feeder);
        let ema = get_ema_price_from_feeder_v1(feeder);

        let spot_i64 = pyth_price_v1::get_price(&spot);
        let ema_i64 = pyth_price_v1::get_price(&ema);

        // A negative or zero price means the oracle is in an invalid state.
        // Return zero divergence so the swap proceeds without a volatility fee
        // rather than aborting the transaction.
        if (pyth_i64_v1::get_is_negative(&spot_i64) || pyth_i64_v1::get_is_negative(&ema_i64)) {
            return rate::zero()
        };

        let spot_raw = pyth_i64_v1::get_magnitude_if_positive(&spot_i64);
        let ema_raw = pyth_i64_v1::get_magnitude_if_positive(&ema_i64);

        if (spot_raw == 0 || ema_raw == 0) return rate::zero();

        let diff = if (spot_raw > ema_raw) { spot_raw - ema_raw } else { ema_raw - spot_raw };
        // divergence = diff * WAD / ema_raw
        // Safe: diff <= ema_raw for reasonable prices, max intermediate = ema_raw * WAD = ~1e13 * 1e18 = 1e31 < u128 max
        let wad: u128 = 1_000_000_000_000_000_000;
        rate::from_raw((diff as u128) * wad / (ema_raw as u128))
    }

    /// Returns the timestamp of the price from a Pyth feeder (for swap price timestamp validation).
    public(friend) fun get_pyth_feeder_timestamp_v1(feeder: &PythFeederV1): u64 {
        let price = get_price_unsafe_v1(feeder);
        pyth_price_v1::get_timestamp(&price)
    }

    public fun max_interval_of(config: &AggPriceConfig): u64 {
        config.max_interval
    }

    public fun max_confidence_of(config: &AggPriceConfig): u64 {
        config.max_confidence
    }

    public fun price_of(self: &AggPrice): Decimal {
        self.price
    }

    public fun precision_of(self: &AggPrice): u64 {
        self.precision
    }

    public fun coins_to_value(self: &AggPrice, amount: u64): Decimal {
        decimal::div_by_u64(
            decimal::mul_with_u64(self.price, amount),
            self.precision,
        )
    }

    public fun value_to_coins(self: &AggPrice, value: Decimal): Decimal {
        decimal::div(
            decimal::mul_with_u64(value, self.precision),
            self.price,
        )
    }

    fun get_abs_diff(x: u64, y: u64): u64 {
        if (x > y) {
            return x - y
        } else {
            return y - x
        }
    }

    #[test_only]
    public fun test_agg_price(price: Decimal, precision: u64): AggPrice {
        AggPrice { price, precision }
    }
}