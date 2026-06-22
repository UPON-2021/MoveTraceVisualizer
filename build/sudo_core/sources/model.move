
module sudo_core::model {
    use sui::dynamic_field;
    use sui::transfer;
    use sui::object::{Self, ID, UID};
    use sui::tx_context::TxContext;

    use sudo_core::admin::AdminCap;
    use sudo_core::rate::{Self, Rate};
    use sudo_core::srate::{Self, SRate};
    use sudo_core::decimal::{Self, Decimal};
    use sudo_core::sdecimal::{Self, SDecimal};

    friend sudo_core::market;
    friend sudo_core::funding;

    struct RebaseFeeModel has key {
        id: UID,

        base: Rate,
        multiplier: Decimal,
    }

    /// Key for dynamic field storing exponent on RebaseFeeModel.
    /// Enables upgrade-compatible quadratic/polynomial scaling: fee = base + multiplier × (deviation)^exponent
    struct RebaseFeeExponentKey has copy, drop, store {}

    struct ReservingFeeModel has key {
        id: UID,

        multiplier: Decimal,
    }

    struct FundingFeeModel has key {
        id: UID,

        multiplier: Decimal,
        max: Rate,
    }

    /// `OiFundingModel` is a struct that contains the fee multiplier and max rate.
    /// It's used to handle the oi when computing the funding fee.
    struct OiFundingModel has key, store {
        id: UID,
        multiplier: Decimal,
        exponent: Decimal,
        max: Rate,
    }

    // Error codes
    const ERR_INVALID_BASE: u64 = 19001;
    const ERR_INVALID_MULTIPLIER: u64 = 19002;
    const ERR_INVALID_MAX_RATE: u64 = 19003;
    const ERR_INVALID_EXPONENT: u64 = 19004;

    const SECONDS_PER_EIGHT_HOUR: u64 = 28800;

    const WAD: u256 = 1_000_000_000_000_000_000;

    const MAX_MODEL_FEE_RATE: u256 = WAD / 100; // 1%
    const MIN_MODEL_FEE_RATE: u256 = WAD / 10000; // 0.01%

    const MAX_MULTIPLIER_RATE: u256 = WAD / 10; // 10%
    const MIN_MULTIPLIER_RATE: u256 = WAD / 10000; // 0.01%

    const MAX_FUNDING_MULTIPLIER_RATE: u256 = WAD / 10; // 10%
    const MIN_FUNDING_MULTIPLIER_RATE: u256 = WAD / 10000000; // 0.00001%

    const MIN_FUNDING_EXPONENT: u256 = WAD; // 1
    const MAX_FUNDING_EXPONENT: u256 = 10 * WAD; // 10

    const MIN_REBASE_EXPONENT: u256 = WAD; // 1 (linear)
    const MAX_REBASE_EXPONENT: u256 = 3 * WAD; // 3 (cubic)

    const MAX_MODEL_BASE_RATE: u256 = WAD / 10; // 10%
    const MIN_MODEL_BASE_RATE: u256 = WAD / 10000; // 0.01%

    fun validate_base(base: u256) {
        assert!(base >= MIN_MODEL_BASE_RATE && base <= MAX_MODEL_BASE_RATE, ERR_INVALID_BASE);
    }

    fun validate_multiplier(multiplier: u256) {
        assert!(multiplier >= MIN_MULTIPLIER_RATE && multiplier <= MAX_MULTIPLIER_RATE, ERR_INVALID_MULTIPLIER);
    }

    fun validate_funding_multiplier(multiplier: u256) {
        assert!(multiplier >= MIN_FUNDING_MULTIPLIER_RATE && multiplier <= MAX_FUNDING_MULTIPLIER_RATE, ERR_INVALID_MULTIPLIER);
    }

    fun validate_exponent_raw(exponent: u256) {
        assert!(exponent >= MIN_FUNDING_EXPONENT && exponent <= MAX_FUNDING_EXPONENT, ERR_INVALID_EXPONENT);
    }

    fun validate_rebase_exponent_raw(exponent: u256) {
        assert!(exponent >= MIN_REBASE_EXPONENT && exponent <= MAX_REBASE_EXPONENT, ERR_INVALID_EXPONENT);
    }

    fun validate_max_rate(max: u256) {
        assert!(max >= MIN_MODEL_FEE_RATE && max <= MAX_MODEL_FEE_RATE, ERR_INVALID_MAX_RATE);
    }

    public(friend) fun create_rebase_fee_model(
        base: Rate,
        multiplier: Decimal,
        ctx: &mut TxContext,
    ): ID {
        let id = object::new(ctx);
        let model_id = object::uid_to_inner(&id);
        transfer::share_object(RebaseFeeModel { id, base, multiplier });
        model_id
    }

    public(friend) fun create_reserving_fee_model(
        multiplier: Decimal,
        ctx: &mut TxContext,
    ): ID {
        let id = object::new(ctx);
        let model_id = object::uid_to_inner(&id);
        transfer::share_object(ReservingFeeModel { id, multiplier });
        model_id
    }

    public(friend) fun create_funding_fee_model(
        multiplier: Decimal,
        max: Rate,
        ctx: &mut TxContext,
    ): ID {
        let id = object::new(ctx);
        let model_id = object::uid_to_inner(&id);
        transfer::share_object(FundingFeeModel { id, multiplier, max });
        model_id
    }

    /// Computes rebase fee rate: fee = base + multiplier × (deviation)^exponent.
    /// - When swap moves ratio toward target: returns base only.
    /// - When swap moves ratio away from target: applies polynomial scaling (e.g. quadratic when exponent=2).
    /// - Exponent is read from dynamic field if set; otherwise defaults to 1 (linear) for backward compatibility.
    public fun compute_rebase_fee_rate(
        model: &RebaseFeeModel,
        increase: bool,
        ratio: Rate,
        target_ratio: Rate,
    ): Rate {
        if ((increase && rate::le(&ratio, &target_ratio))
            || (!increase && rate::ge(&ratio, &target_ratio))) {
            model.base
        } else {
            let deviation = rate::diff(ratio, target_ratio);
            let exponent = get_rebase_fee_exponent(model);
            let deviation_dec = decimal::from_rate(deviation);
            let exponent_u64 = decimal::floor_u64(decimal::from_raw(exponent));
            let deviation_pow = if (exponent_u64 == 0) {
                decimal::one()
            } else {
                decimal::pow_u64(deviation_dec, exponent_u64)
            };
            let delta_rate = decimal::mul_with_rate(
                model.multiplier,
                decimal::to_rate(deviation_pow),
            );
            rate::add(model.base, decimal::to_rate(delta_rate))
        }
    }

    fun get_rebase_fee_exponent(model: &RebaseFeeModel): u256 {
        let key = RebaseFeeExponentKey {};
        if (dynamic_field::exists_(&model.id, key)) {
            *dynamic_field::borrow(&model.id, key)
        } else {
            WAD // default 1 (linear) for backward compatibility
        }
    }

    public fun compute_reserving_fee_rate(
        model: &ReservingFeeModel,
        utilization: Rate,
        elapsed: u64,
    ): Rate {
        let daily_rate = decimal::to_rate(
            decimal::mul_with_rate(model.multiplier, utilization)
        );
        rate::div_by_u64(
            rate::mul_with_u64(daily_rate, elapsed),
            SECONDS_PER_EIGHT_HOUR,
        )
    }

    public fun compute_funding_fee_rate(
        model: &FundingFeeModel,
        pnl_per_lp: SDecimal,
        elapsed: u64,
    ): SRate {
        let daily_rate = decimal::to_rate(
            decimal::mul(model.multiplier, sdecimal::value(&pnl_per_lp))
        );
        if (rate::gt(&daily_rate, &model.max)) {
            daily_rate = model.max;
        };
        let seconds_rate = rate::div_by_u64(
            rate::mul_with_u64(daily_rate, elapsed),
            SECONDS_PER_EIGHT_HOUR,
        );
        srate::from_rate(
            !sdecimal::is_positive(&pnl_per_lp),
            seconds_rate,
        )
    }

    public fun compute_oi_funding_rate(
        model: &OiFundingModel,
        oi_long: Decimal,
        oi_short: Decimal,
        elapsed: u64,
    ): SRate {
        compute_oi_funding_rate_capped(model, oi_long, oi_short, decimal::zero(), decimal::zero(), elapsed)
    }

    public(friend) fun compute_oi_funding_rate_capped(
        model: &OiFundingModel,
        oi_long: Decimal,
        oi_short: Decimal,
        max_oi_long: Decimal,
        max_oi_short: Decimal,
        elapsed: u64,
    ): SRate {
        // When both OI caps are configured, normalize OI by its cap so that:
        //   - a tiny position relative to the cap produces a small rate
        //   - the rate grows faster as OI approaches the cap
        //   skew = (oi_long / max_oi_long) - (oi_short / max_oi_short)  ∈ [-1, 1]
        //   rate = multiplier × skew ^ exponent
        //
        // When caps are not configured (both zero), fall back to the original
        // relative-imbalance formula: (long - short)^n / total.
        let skew = if (!decimal::is_zero(&max_oi_long) && !decimal::is_zero(&max_oi_short)) {
            // norm_long = clamp(oi_long / max_oi_long, 0, 1)
            let norm_long = {
                let ratio = decimal::div(oi_long, max_oi_long);
                if (decimal::gt(&ratio, &decimal::one())) { decimal::one() } else { ratio }
            };
            // norm_short = clamp(oi_short / max_oi_short, 0, 1)
            let norm_short = {
                let ratio = decimal::div(oi_short, max_oi_short);
                if (decimal::gt(&ratio, &decimal::one())) { decimal::one() } else { ratio }
            };
            sdecimal::sub(
                sdecimal::from_decimal(true, norm_long),
                sdecimal::from_decimal(true, norm_short),
            )
        } else {
            // Fallback: (long - short) / total
            let total = decimal::add(oi_long, oi_short);
            if (decimal::is_zero(&total)) {
                return srate::zero()
            };
            sdecimal::div(
                sdecimal::sub(
                    sdecimal::from_decimal(true, oi_long),
                    sdecimal::from_decimal(true, oi_short),
                ),
                sdecimal::from_decimal(true, total),
            )
        };

        if (sdecimal::is_zero(&skew)) {
            return srate::zero()
        };

        // Capture the sign of skew before raising to the power.
        // pow_u64 on a negative SDecimal with an even exponent would flip the sign
        // (negative × negative = positive), producing the wrong funding direction.
        // Fix: always raise the absolute value and re-apply the original sign.
        let skew_is_positive = sdecimal::is_positive(&skew);
        let skew_abs = sdecimal::from_decimal(true, sdecimal::value(&skew));

        // rate = multiplier × |skew|^exponent, capped at model.max
        let skew_pow = sdecimal::pow_u64(skew_abs, decimal::floor_u64(model.exponent));
        let daily_rate = decimal::to_rate(
            decimal::mul_with_rate(model.multiplier, decimal::to_rate(sdecimal::value(&skew_pow)))
        );

        if (rate::gt(&daily_rate, &model.max)) {
            daily_rate = model.max;
        };

        let seconds_rate = rate::div_by_u64(
            rate::mul_with_u64(daily_rate, elapsed),
            SECONDS_PER_EIGHT_HOUR,
        );

        srate::from_rate(skew_is_positive, seconds_rate)
    }

    public entry fun update_rebase_fee_model(
        _a: &AdminCap,
        model: &mut RebaseFeeModel,
        base: u128,
        multiplier: u256,
        _ctx: &mut TxContext,
    ) {
        model.base = rate::from_raw(base);
        model.multiplier = decimal::from_raw(multiplier);
    }

    /// Sets the exponent for polynomial rebase fee scaling: fee = base + multiplier × (deviation)^exponent.
    /// - exponent=1 (WAD): linear (default if not set)
    /// - exponent=2 (2*WAD): quadratic - small deviations stay cheap, large deviations get expensive
    /// - exponent=3 (3*WAD): cubic
    public entry fun set_rebase_fee_exponent(
        _a: &AdminCap,
        model: &mut RebaseFeeModel,
        exponent: u256,
        _ctx: &mut TxContext,
    ) {
        validate_rebase_exponent_raw(exponent);
        let key = RebaseFeeExponentKey {};
        if (dynamic_field::exists_(&model.id, key)) {
            let existing = dynamic_field::borrow_mut(&mut model.id, key);
            *existing = exponent;
        } else {
            dynamic_field::add(&mut model.id, key, exponent);
        };
    }

    public entry fun update_reserving_fee_model(
        _a: &AdminCap,
        model: &mut ReservingFeeModel,
        multiplier: u256,
        _ctx: &mut TxContext,
    ) {
        model.multiplier = decimal::from_raw(multiplier);
    }

    public entry fun update_funding_fee_model(
        _a: &AdminCap,
        model: &mut FundingFeeModel,
        multiplier: u256,
        max: u128,
        _ctx: &mut TxContext,
    ) {
        model.multiplier = decimal::from_raw(multiplier);
        model.max = rate::from_raw(max);
    }

    /// Create a new `OiFundingModel` object.
    public(friend) fun create_oi_funding_model(
        multiplier: Decimal,
        exponent: Decimal,
        max: Rate,
        ctx: &mut TxContext,
    ): OiFundingModel {
        validate_funding_multiplier(decimal::to_raw(multiplier));
        validate_exponent_raw(decimal::to_raw(exponent));

        let id = object::new(ctx);
        OiFundingModel { id, multiplier, exponent, max }
    }

    /// Update the `OiFundingModel`.
    public(friend) fun update_oi_funding_model(
        model: &mut OiFundingModel,
        multiplier: u256,
        exponent: u256,
        max: u128,
    ) {
        validate_funding_multiplier(multiplier);
        validate_exponent_raw(exponent);

        model.multiplier = decimal::from_raw(multiplier);
        model.exponent = decimal::from_raw(exponent);
        model.max = rate::from_raw(max);
    }
}