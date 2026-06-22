
module sudo_core::position {
    use std::option::{Self, Option};

    use sui::balance::{Self, Balance};
    
    use sudo_core::rate::{Self, Rate};
    use sudo_core::srate::{Self, SRate};
    use sudo_core::decimal::{Self, Decimal};
    use sudo_core::sdecimal::{Self, SDecimal};
    use sudo_core::agg_price::{Self, AggPrice};

    friend sudo_core::pool;
    friend sudo_core::market;
    #[test_only]
    friend sudo_core::position_tests;

    const OK: u64 = 0;

    const ERR_ALREADY_CLOSED: u64 = 1;
    const ERR_POSITION_NOT_CLOSED: u64 = 2;
    const ERR_INVALID_PLEDGE: u64 = 3;
    const ERR_INVALID_REDEEM_AMOUNT: u64 = 4;
    const ERR_INVALID_OPEN_AMOUNT: u64 = 5;
    const ERR_INVALID_DECREASE_AMOUNT: u64 = 6;
    const ERR_INSUFFICIENT_COLLATERAL: u64 = 7;
    const ERR_INSUFFICIENT_RESERVED: u64 = 8;
    const ERR_COLLATERAL_VALUE_TOO_LESS: u64 = 9;
    const ERR_HOLDING_DURATION_TOO_SHORT: u64 = 10;
    const ERR_LEVERAGE_TOO_LARGE: u64 = 11;
    const ERR_LIQUIDATION_TRIGGERED: u64 = 12;
    const ERR_LIQUIDATION_NOT_TRIGGERED: u64 = 13;
    const ERR_EXCEED_MAX_RESERVED: u64 = 14;
    const ERR_COLLATERAL_PRICE_EXCEED_THRESHOLD: u64 = 15;
    const ERR_INVALID_LIQUIDATION_PERCENTAGE: u64 = 16;
    const ERR_INVALID_LIQUIDATION_THRESHOLD: u64 = 19;
    const ERR_INVALID_LIQUIDATION_BONUS_PERCENTAGE: u64 = 17;
    const ERR_INVALID_LIQUIDATION_FEE_AND_BONUS: u64 = 18;

    const WAD: u128 = 1_000_000_000_000_000_000;
    const MAX_LIQUIDATION_THRESHOLD_RATE: u128 = 999 * WAD / 1000;  // 99.9%
    const MIN_LIQUIDATION_THRESHOLD_RATE: u128 = WAD / 100;  // 1%
    const MAX_LIQUIDATION_BONUS_RATE: u128 = 10 * WAD / 100; // 10%
    const MIN_LIQUIDATION_BONUS_RATE: u128 = WAD / 100; // 1%

    // === Storage ===
    struct PositionConfig has copy, drop, store {
        max_leverage: u64,
        min_holding_duration: u64,
        max_reserved_multiplier: u64,
        min_collateral_value: Decimal,
        open_fee_bps: Rate,
        decrease_fee_bps: Rate,
        liquidation_threshold: Rate, // < WAD
        liquidation_bonus: Rate, // < WAD
    }

    // `PositionInstantExitFeeConfig` contains tiered instant exit fee configuration
    struct PositionInstantExitFeeConfig has copy, drop, store {
        instant_exit_tier_1_duration_threshold: u64,
        instant_exit_tier_1_fee_bps: Rate,
        instant_exit_tier_1_fee_enabled: bool,
        instant_exit_tier_2_duration_threshold: u64,
        instant_exit_tier_2_fee_bps: Rate,
        instant_exit_tier_2_fee_enabled: bool,
        instant_exit_tier_3_duration_threshold: u64,
        instant_exit_tier_3_fee_bps: Rate,
        instant_exit_tier_3_fee_enabled: bool,
    }

    struct Position<phantom C> has store {
        closed: bool,
        config: PositionConfig,
        open_timestamp: u64,
        position_amount: u64,
        position_size: Decimal,
        reserving_fee_amount: Decimal,
        funding_fee_value: SDecimal,
        last_reserving_rate: Rate,
        last_funding_rate: SRate,
        reserved: Balance<C>,
        collateral: Balance<C>,
    }

    // === Cache State ===

    struct OpenPositionResult<phantom C> {
        position: Position<C>,
        open_fee: Balance<C>,
        open_fee_amount: Decimal,
    }

    struct DecreasePositionResult<phantom C> {
        closed: bool,
        has_profit: bool,
        settled_amount: u64,
        decreased_reserved_amount: u64,
        decrease_size: Decimal,
        reserving_fee_amount: Decimal,
        decrease_fee_value: Decimal,
        reserving_fee_value: Decimal,
        funding_fee_value: SDecimal,
        to_vault: Balance<C>,
        to_trader: Balance<C>,
    }

    struct DecreasePositionResultV2<phantom C> {
        closed: bool,
        has_profit: bool,
        settled_amount: u64,
        decreased_reserved_amount: u64,
        decrease_size: Decimal,
        reserving_fee_amount: Decimal,
        decrease_fee_value: Decimal,
        reserving_fee_value: Decimal,
        funding_fee_value: SDecimal,
        instant_exit_fee_value: Decimal,
        instant_exit_fee_tier: u8,
        to_vault: Balance<C>,
        to_trader: Balance<C>,
    }

    public(friend) fun new_position_config(
        max_leverage: u64,
        min_holding_duration: u64,
        max_reserved_multiplier: u64,
        min_collateral_value: u256,
        open_fee_bps: u128,
        decrease_fee_bps: u128,
        liquidation_threshold: u128,
        liquidation_bonus: u128,
    ): PositionConfig {
        assert!(
            liquidation_threshold >= MIN_LIQUIDATION_THRESHOLD_RATE && liquidation_threshold <= MAX_LIQUIDATION_THRESHOLD_RATE,
            ERR_INVALID_LIQUIDATION_THRESHOLD,
        );
        assert!(
            liquidation_bonus >= MIN_LIQUIDATION_BONUS_RATE && liquidation_bonus <= MAX_LIQUIDATION_BONUS_RATE,
            ERR_INVALID_LIQUIDATION_BONUS_PERCENTAGE,
        );
        PositionConfig {
            max_leverage,
            min_holding_duration,
            max_reserved_multiplier,
            min_collateral_value: decimal::from_raw(min_collateral_value),
            open_fee_bps: rate::from_raw(open_fee_bps),
            decrease_fee_bps: rate::from_raw(decrease_fee_bps),
            liquidation_threshold: rate::from_raw(liquidation_threshold),
            liquidation_bonus: rate::from_raw(liquidation_bonus),
        }
    }

    // Add this function after the struct definitions
    public(friend) fun new_position_instant_exit_fee_config(
        tier_1_duration_threshold: u64,
        tier_1_fee_bps: Rate,
        tier_1_fee_enabled: bool,
        tier_2_duration_threshold: u64,
        tier_2_fee_bps: Rate,
        tier_2_fee_enabled: bool,
        tier_3_duration_threshold: u64,
        tier_3_fee_bps: Rate,
        tier_3_fee_enabled: bool,
    ): PositionInstantExitFeeConfig {
        PositionInstantExitFeeConfig {
            instant_exit_tier_1_duration_threshold: tier_1_duration_threshold,
            instant_exit_tier_1_fee_bps: tier_1_fee_bps,
            instant_exit_tier_1_fee_enabled: tier_1_fee_enabled,
            instant_exit_tier_2_duration_threshold: tier_2_duration_threshold,
            instant_exit_tier_2_fee_bps: tier_2_fee_bps,
            instant_exit_tier_2_fee_enabled: tier_2_fee_enabled,
            instant_exit_tier_3_duration_threshold: tier_3_duration_threshold,
            instant_exit_tier_3_fee_bps: tier_3_fee_bps,
            instant_exit_tier_3_fee_enabled: tier_3_fee_enabled,
        }
    }

    // Add this function after the struct definitions
    public(friend) fun clone_position_instant_exit_fee_config(
        instant_exit_fee_config_orig: &PositionInstantExitFeeConfig,
    ): PositionInstantExitFeeConfig {
        PositionInstantExitFeeConfig {
            instant_exit_tier_1_duration_threshold: instant_exit_fee_config_orig.instant_exit_tier_1_duration_threshold,
            instant_exit_tier_1_fee_bps: instant_exit_fee_config_orig.instant_exit_tier_1_fee_bps,
            instant_exit_tier_1_fee_enabled: instant_exit_fee_config_orig.instant_exit_tier_1_fee_enabled,
            instant_exit_tier_2_duration_threshold: instant_exit_fee_config_orig.instant_exit_tier_2_duration_threshold,
            instant_exit_tier_2_fee_bps: instant_exit_fee_config_orig.instant_exit_tier_2_fee_bps,
            instant_exit_tier_2_fee_enabled: instant_exit_fee_config_orig.instant_exit_tier_2_fee_enabled,
            instant_exit_tier_3_duration_threshold: instant_exit_fee_config_orig.instant_exit_tier_3_duration_threshold,
            instant_exit_tier_3_fee_bps: instant_exit_fee_config_orig.instant_exit_tier_3_fee_bps,
            instant_exit_tier_3_fee_enabled: instant_exit_fee_config_orig.instant_exit_tier_3_fee_enabled,
        }
    }

    // Function to update an existing PositionInstantExitFeeConfig
    public(friend) fun set_position_instant_exit_fee_config(
        config: &mut PositionInstantExitFeeConfig,
        tier_1_duration_threshold: u64,
        tier_1_fee_enabled: bool,
        tier_1_fee_bps: Rate,
        tier_2_duration_threshold: u64,
        tier_2_fee_enabled: bool,
        tier_2_fee_bps: Rate,
        tier_3_duration_threshold: u64,
        tier_3_fee_enabled: bool,
        tier_3_fee_bps: Rate,
    ): PositionInstantExitFeeConfig {
        config.instant_exit_tier_1_duration_threshold = tier_1_duration_threshold;
        config.instant_exit_tier_1_fee_bps = tier_1_fee_bps;
        config.instant_exit_tier_1_fee_enabled = tier_1_fee_enabled;
        config.instant_exit_tier_2_duration_threshold = tier_2_duration_threshold;
        config.instant_exit_tier_2_fee_bps = tier_2_fee_bps;
        config.instant_exit_tier_2_fee_enabled = tier_2_fee_enabled;
        config.instant_exit_tier_3_duration_threshold = tier_3_duration_threshold;
        config.instant_exit_tier_3_fee_bps = tier_3_fee_bps;
        config.instant_exit_tier_3_fee_enabled = tier_3_fee_enabled;
        *config
    }

    // Add a helper for creating default/zero config
    public(friend) fun default_position_instant_exit_fee_config(): PositionInstantExitFeeConfig {
        PositionInstantExitFeeConfig {
            instant_exit_tier_1_duration_threshold: 0,
            instant_exit_tier_1_fee_bps: rate::zero(),
            instant_exit_tier_1_fee_enabled: false,
            instant_exit_tier_2_duration_threshold: 0,
            instant_exit_tier_2_fee_bps: rate::zero(),
            instant_exit_tier_2_fee_enabled: false,
            instant_exit_tier_3_duration_threshold: 0,
            instant_exit_tier_3_fee_bps: rate::zero(),
            instant_exit_tier_3_fee_enabled: false,
        }
    }

    public(friend) fun open_position_v1<C>(
        config: &PositionConfig,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        liquidity: &mut Balance<C>,
        collateral: &mut Balance<C>,
        collateral_price_threshold: Decimal,
        open_amount: u64,
        reserve_amount: u64,
        reserving_rate: Rate,
        funding_rate: SRate,
        timestamp: u64,
    ): OpenPositionResult<C> {
        assert!(balance::value(collateral) > 0, ERR_INVALID_PLEDGE);
        assert!(
            decimal::ge(
                &agg_price::price_of(collateral_price),
                &collateral_price_threshold,
            ),
            ERR_COLLATERAL_PRICE_EXCEED_THRESHOLD,
        );
        assert!(open_amount > 0, ERR_INVALID_OPEN_AMOUNT);
        assert!(
            balance::value(collateral) * config.max_reserved_multiplier >= reserve_amount,
            ERR_EXCEED_MAX_RESERVED,
        );

        // compute position size
        let open_size = agg_price::coins_to_value(index_price, open_amount);

        // compute fee
        let open_fee_value = decimal::mul_with_rate(open_size, config.open_fee_bps);
        let open_fee_amount_dec = agg_price::value_to_coins(collateral_price, open_fee_value);
        let open_fee_amount = decimal::ceil_u64(open_fee_amount_dec);
        assert!(open_fee_amount <= balance::value(collateral), ERR_INSUFFICIENT_COLLATERAL);

        // compute collateral value
        let collateral_value = agg_price::coins_to_value(
            collateral_price,
            balance::value(collateral) - open_fee_amount,
        );
        assert!(decimal::ge(&collateral_value, &config.min_collateral_value), ERR_COLLATERAL_VALUE_TOO_LESS);

        // validate leverage
        let ok = check_leverage(config, collateral_value, open_amount, index_price);
        assert!(ok, ERR_LEVERAGE_TOO_LARGE);

        // take away open fee
        let open_fee = balance::split(collateral, open_fee_amount);

        // construct position
        let position = Position {
            closed: false,
            config: *config,
            open_timestamp: timestamp,
            position_amount: open_amount,
            position_size: open_size,
            reserving_fee_amount: decimal::zero(),
            funding_fee_value: sdecimal::zero(),
            last_reserving_rate: reserving_rate,
            last_funding_rate: funding_rate,
            reserved: balance::split(liquidity, reserve_amount),
            collateral: balance::withdraw_all(collateral),
        };

        OpenPositionResult {
            position,
            open_fee,
            open_fee_amount: open_fee_amount_dec,
        }
    }

    public(friend) fun unwrap_open_position_result<C>(
        res: OpenPositionResult<C>,
    ): (Position<C>, Balance<C>, Decimal) {
        let OpenPositionResult { position, open_fee, open_fee_amount } = res;

        (position, open_fee, open_fee_amount)
    }

    public(friend) fun decrease_position_v2<C>(
        position: &mut Position<C>,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        collateral_price_threshold: Decimal,
        long: bool,
        decrease_amount: u64,
        reserving_rate: Rate,
        funding_rate: SRate,
        instant_exit_fee_config: &PositionInstantExitFeeConfig,
        timestamp: u64,
    ): DecreasePositionResultV2<C> {
        assert!(!position.closed, ERR_ALREADY_CLOSED);
        assert!(
            decimal::ge(
                &agg_price::price_of(collateral_price),
                &collateral_price_threshold,
            ),
            ERR_COLLATERAL_PRICE_EXCEED_THRESHOLD
        );
        assert!(
            decrease_amount > 0 && decrease_amount <= position.position_amount,
            ERR_INVALID_DECREASE_AMOUNT
        );

        let decrease_size = decimal::mul_div_by_64(
            position.position_size,
            decimal::from_u64(decrease_amount),
            position.position_amount,
        );

        // compute delta size
        let delta_size = compute_delta_size(position, index_price, long);
        let settled_delta_size = sdecimal::div_by_u64(
            sdecimal::mul_with_u64(delta_size, decrease_amount),
            position.position_amount,
        );
        delta_size = sdecimal::sub(delta_size, settled_delta_size);

        // check holding duration
        assert!(
            check_holding_duration(position, &settled_delta_size, timestamp),
            ERR_HOLDING_DURATION_TOO_SHORT
        );

        // compute fees
        let reserving_fee_amount = compute_reserving_fee_amount(position, reserving_rate);
        let reserving_fee_value = agg_price::coins_to_value(
            collateral_price,
            decimal::ceil_u64(reserving_fee_amount),
        );
        let funding_fee_value = compute_funding_fee_value(position, funding_rate);
        let decrease_fee_value = decimal::mul_with_rate(
            decrease_size,
            position.config.decrease_fee_bps,
        );

        // calculate instant exit fee based on holding duration
        let holding_duration = timestamp - position.open_timestamp;
        let (instant_exit_fee_value, instant_exit_fee_tier) = calculate_instant_exit_fee(
            decrease_size,
            holding_duration,
            instant_exit_fee_config,
            settled_delta_size,
        );

        // impact fees on settled delta size
        settled_delta_size = sdecimal::sub(
            settled_delta_size,
            sdecimal::add_with_decimal(
                funding_fee_value,
                decimal::add(
                    decimal::add(decrease_fee_value, reserving_fee_value),
                    instant_exit_fee_value,
                ),
            ),
        );

        let closed = decrease_amount == position.position_amount;

        // handle settlement
        let has_profit = sdecimal::is_positive(&settled_delta_size);
        let settled_amount = agg_price::value_to_coins(
            collateral_price,
            sdecimal::value(&settled_delta_size),
        );
        let settled_amount = if (has_profit) {
            let profit_amount = decimal::floor_u64(settled_amount);
            if (profit_amount >= balance::value(&position.reserved)) {
                // should close position if reserved is not enough to pay profit
                closed = true;
                profit_amount = balance::value(&position.reserved);
            };
            
            profit_amount
        } else {
            let loss_amount = decimal::ceil_u64(settled_amount);
            if (loss_amount >= balance::value(&position.collateral)) {
                // should close position if collateral is not enough to pay loss
                closed = true;
                loss_amount = balance::value(&position.collateral);
            };

            loss_amount
        };
        let decreased_reserved_amount = if (closed) {
            balance::value(&position.reserved)
        } else {
            if (has_profit) { settled_amount } else { 0 }
        };

        let position_amount = position.position_amount - decrease_amount;
        let position_size = decimal::sub(position.position_size, decrease_size);

        // should check the position if not closed
        if (!closed) {
            // compute collateral value
            let collateral_value = agg_price::coins_to_value(
                collateral_price,
                if (has_profit) {
                    balance::value(&position.collateral)
                } else {
                    balance::value(&position.collateral) - settled_amount
                },
            );
            assert!(
                decimal::ge(&collateral_value, &position.config.min_collateral_value),
                ERR_COLLATERAL_VALUE_TOO_LESS
            );

            // validate leverage
            assert!(
                check_leverage(&position.config, collateral_value, position_amount, index_price),
                ERR_LEVERAGE_TOO_LARGE
            );

            // check liquidation
            assert!(
                !check_liquidation(&position.config, collateral_value, &delta_size),
                ERR_LIQUIDATION_TRIGGERED
            );
        };

        // update position
        position.closed = closed;
        position.position_amount = position_amount;
        position.position_size = position_size;
        position.reserving_fee_amount = decimal::zero();
        position.funding_fee_value = sdecimal::zero();
        position.last_funding_rate = funding_rate;
        position.last_reserving_rate = reserving_rate;

        let (to_vault, to_trader) = if (has_profit) {
            (
                balance::zero(),
                balance::split(&mut position.reserved, settled_amount),
            )
        } else {
            (
                balance::split(&mut position.collateral, settled_amount),
                balance::zero(),
            )
        };

        if (closed) {
            let _ = balance::join(&mut to_vault, balance::withdraw_all(&mut position.reserved));
            let _ = balance::join(&mut to_trader, balance::withdraw_all(&mut position.collateral));
        };

        DecreasePositionResultV2 {
            closed,
            has_profit,
            settled_amount,
            decreased_reserved_amount,
            decrease_size,
            reserving_fee_amount,
            decrease_fee_value,
            reserving_fee_value,
            funding_fee_value,
            instant_exit_fee_value,
            instant_exit_fee_tier,
            to_vault,
            to_trader,
        }
    }

    public(friend) fun unwrap_decrease_position_result_v2<C>(res: DecreasePositionResultV2<C>): (
        bool,
        bool,
        u64,
        u64,
        Decimal,
        Decimal,
        Decimal,
        Decimal,
        SDecimal,
        Decimal,
        u8,
        Balance<C>,
        Balance<C>,
    ) {
        let DecreasePositionResultV2 {
            closed,
            has_profit,
            settled_amount,
            decreased_reserved_amount,
            decrease_size,
            reserving_fee_amount,
            decrease_fee_value,
            reserving_fee_value,
            funding_fee_value,
            instant_exit_fee_value,
            instant_exit_fee_tier,
            to_vault,
            to_trader,
        } = res;

        (
            closed,
            has_profit,
            settled_amount,
            decreased_reserved_amount,
            decrease_size,
            reserving_fee_amount,
            decrease_fee_value,
            reserving_fee_value,
            funding_fee_value,
            instant_exit_fee_value,
            instant_exit_fee_tier,
            to_vault,
            to_trader,
        )
    }

    public(friend) fun decrease_reserved_from_position<C>(
        position: &mut Position<C>,
        decrease_amount: u64,
        reserving_rate: Rate,
    ): Balance<C> {
        assert!(!position.closed, ERR_ALREADY_CLOSED);
        assert!(
            decrease_amount < balance::value(&position.reserved),
            ERR_INSUFFICIENT_RESERVED,
        );

        // compute fee
        let reserving_fee_amount = compute_reserving_fee_amount(position, reserving_rate);

        // update position
        position.reserving_fee_amount = reserving_fee_amount;
        position.last_reserving_rate = reserving_rate;

        balance::split(&mut position.reserved, decrease_amount)
    }

    public(friend) fun pledge_in_position<C>(
        position: &mut Position<C>,
        pledge: Balance<C>,
    ) {
        assert!(!position.closed, ERR_ALREADY_CLOSED);
        // handle pledge
        assert!(balance::value(&pledge) > 0, ERR_INVALID_PLEDGE);
        let _ = balance::join(&mut position.collateral, pledge);
    }

    public(friend) fun redeem_from_position<C>(
        position: &mut Position<C>,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        long: bool,
        redeem_amount: u64,
        reserving_rate: Rate,
        funding_rate: SRate,
        timestamp: u64,
    ): Balance<C> {
        assert!(!position.closed, ERR_ALREADY_CLOSED);
        assert!(
            redeem_amount > 0
                && redeem_amount < balance::value(&position.collateral),
            ERR_INVALID_REDEEM_AMOUNT,
        );

        // compute delta size
        let delta_size = compute_delta_size(position, index_price, long);

        // check holding duration
        let ok = check_holding_duration(position, &delta_size, timestamp);
        assert!(ok, ERR_HOLDING_DURATION_TOO_SHORT);

        // compute fee
        let reserving_fee_amount = compute_reserving_fee_amount(position, reserving_rate);
        let reserving_fee_value = agg_price::coins_to_value(
            collateral_price,
            decimal::ceil_u64(reserving_fee_amount),
        );
        let funding_fee_value = compute_funding_fee_value(position, funding_rate);

        // impact fee on delta size
        delta_size = sdecimal::sub(
            delta_size,
            sdecimal::add_with_decimal(funding_fee_value, reserving_fee_value),
        );

        // update position
        position.reserving_fee_amount = reserving_fee_amount;
        position.funding_fee_value = funding_fee_value;
        position.last_reserving_rate = reserving_rate;
        position.last_funding_rate = funding_rate;

        // redeem
        let redeem = balance::split(&mut position.collateral, redeem_amount);

        // make sure after redeem we will not exceed max reserved
        assert!(
            balance::value(&position.collateral) * position.config.max_reserved_multiplier >= balance::value(&position.reserved),
            ERR_EXCEED_MAX_RESERVED,
        );

        // compute collateral value
        let collateral_value = agg_price::coins_to_value(
            collateral_price,
            balance::value(&position.collateral),
        );
        assert!(
            decimal::ge(&collateral_value, &position.config.min_collateral_value),
            ERR_COLLATERAL_VALUE_TOO_LESS,
        );

        // validate leverage
        ok = check_leverage(
            &position.config,
            collateral_value,
            position.position_amount,
            index_price,
        );
        assert!(ok, ERR_LEVERAGE_TOO_LARGE);

        // validate liquidation
        ok = check_liquidation(&position.config, collateral_value, &delta_size);
        assert!(!ok, ERR_LIQUIDATION_TRIGGERED);

        redeem
    }

    public(friend) fun liquidate_position<C>(
        position: &mut Position<C>,
        collateral_price: &AggPrice,
        index_price: &AggPrice,
        long: bool,
        reserving_rate: Rate,
        funding_rate: SRate,
        liquidation_fee_rate: Rate,
    ): (
        u64,
        u64,
        u64,
        u64,
        Decimal,
        Decimal,
        Decimal,
        SDecimal,
        u64,
        Decimal,
        Balance<C>,
        Balance<C>,
        Balance<C>,
    ) {
        assert!(!position.closed, ERR_ALREADY_CLOSED);

        // compute delta size
        let delta_size = compute_delta_size(position, index_price, long);

        // compute fee
        let reserving_fee_amount = compute_reserving_fee_amount(position, reserving_rate);
        let reserving_fee_value = agg_price::coins_to_value(
            collateral_price,
            decimal::ceil_u64(reserving_fee_amount),
        );
        let funding_fee_value = compute_funding_fee_value(position, funding_rate);

        // impact fee on delta size
        delta_size = sdecimal::sub(
            delta_size,
            sdecimal::add_with_decimal(funding_fee_value, reserving_fee_value),
        );

        // compute collateral value
        let collateral_value = agg_price::coins_to_value(
            collateral_price,
            balance::value(&position.collateral),
        );

        // liquidation check
        let ok = check_liquidation(&position.config, collateral_value, &delta_size);
        assert!(ok, ERR_LIQUIDATION_NOT_TRIGGERED);

        let position_amount = position.position_amount;
        let position_size = position.position_size;
        let collateral_amount = balance::value(&position.collateral);
        let reserved_amount = balance::value(&position.reserved);

        // update position
        position.closed = true;
        position.position_amount = 0;
        position.position_size = decimal::zero();
        position.reserving_fee_amount = decimal::zero();
        position.funding_fee_value = sdecimal::zero();
        position.last_funding_rate = funding_rate;
        position.last_reserving_rate = reserving_rate;

        // compute liquidation fee
        let liquidation_fee_amount = decimal::floor_u64(
            decimal::mul_with_rate(
                decimal::from_u64(collateral_amount),
                liquidation_fee_rate,
            )
        );
        let liquidation_fee_value = agg_price::coins_to_value(
            collateral_price,
            liquidation_fee_amount,
        );

        // compute liquidation bonus
        let bonus_amount = decimal::floor_u64(
            decimal::mul_with_rate(
                decimal::from_u64(collateral_amount),
                position.config.liquidation_bonus,
            )
        );

        // validate fee + bonus doesn't exceed collateral
        assert!(
            liquidation_fee_amount + bonus_amount < collateral_amount,
            ERR_INVALID_LIQUIDATION_FEE_AND_BONUS,
        );

        // split fee from collateral first
        let to_fee_collector = balance::split(&mut position.collateral, liquidation_fee_amount);

        // then split bonus
        let to_liquidator = balance::split(&mut position.collateral, bonus_amount);
        let to_vault = balance::withdraw_all(&mut position.reserved);
        let _ = balance::join(&mut to_vault, balance::withdraw_all(&mut position.collateral));

        (
            bonus_amount,
            collateral_amount,
            position_amount,
            reserved_amount,
            position_size,
            reserving_fee_amount,
            reserving_fee_value,
            funding_fee_value,
            liquidation_fee_amount,
            liquidation_fee_value,
            to_vault,
            to_fee_collector,
            to_liquidator,
        )
    }

    public(friend) fun destroy_position<C>(position: Position<C>) {
        // unwrap position
        let Position {
            closed,
            config: _,
            open_timestamp: _,
            position_amount: _,
            position_size: _,
            reserving_fee_amount: _,
            funding_fee_value: _,
            last_reserving_rate: _,
            last_funding_rate: _,
            reserved,
            collateral,
        } = position;
        assert!(closed, ERR_POSITION_NOT_CLOSED);

        balance::destroy_zero(reserved);
        balance::destroy_zero(collateral);
    }

    /// public read functions

    public fun config_max_leverage(config: &PositionConfig): u64 {
        config.max_leverage
    }

    public fun config_min_holding_duration(config: &PositionConfig): u64 {
        config.min_holding_duration
    }

    public fun config_max_reserved_multiplier(config: &PositionConfig): u64 {
        config.max_reserved_multiplier
    }

    public fun config_min_collateral_value(config: &PositionConfig): Decimal {
        config.min_collateral_value
    }

    public fun config_open_fee_bps(config: &PositionConfig): Rate {
        config.open_fee_bps
    }

    public fun config_decrease_fee_bps(config: &PositionConfig): Rate {
        config.decrease_fee_bps
    }

    public fun config_liquidation_threshold(config: &PositionConfig): Rate {
        config.liquidation_threshold
    }

    public fun config_liquidation_bonus(config: &PositionConfig): Rate {
        config.liquidation_bonus
    }

    public fun closed<C>(position: &Position<C>): bool {
        position.closed
    }

    public fun position_config<C>(position: &Position<C>): &PositionConfig {
        &position.config
    }

    public fun open_timestamp<C>(position: &Position<C>): u64 {
        position.open_timestamp
    }

    public fun position_amount<C>(position: &Position<C>): u64 {
        position.position_amount
    }

    public fun position_size<C>(position: &Position<C>): Decimal {
        position.position_size
    }

    public fun collateral_amount<C>(position: &Position<C>): u64 {
        balance::value(&position.collateral)
    }

    public fun reserved_amount<C>(position: &Position<C>): u64 {
        balance::value(&position.reserved)
    }

    public fun compute_reserving_fee_amount<C>(
        position: &Position<C>,
        reserving_rate: Rate,
    ): Decimal {
        let delta_fee = decimal::mul_with_rate(
            decimal::from_u64(balance::value(&position.reserved)),
            rate::sub(reserving_rate, position.last_reserving_rate),
        );
        decimal::add(position.reserving_fee_amount, delta_fee)
    }

    public fun compute_funding_fee_value<C>(
        position: &Position<C>,
        funding_rate: SRate,
    ): SDecimal {
        let delta_rate = srate::sub(
            funding_rate,
            position.last_funding_rate,
        );
        let delta_fee = sdecimal::from_decimal(
            srate::is_positive(&delta_rate),
            decimal::mul_with_rate(
                position.position_size,
                srate::value(&delta_rate),
            ),
        );
        sdecimal::add(position.funding_fee_value, delta_fee)
    }

    // delta_size = |amount * new_price - size|
    public fun compute_delta_size<C>(
        position: &Position<C>,
        index_price: &AggPrice,
        long: bool,
    ): SDecimal {
        let latest_size = agg_price::coins_to_value(
            index_price,
            position.position_amount,
        );
        let cmp = decimal::gt(&latest_size, &position.position_size);
        let (has_profit, delta) = if (cmp) {
            (long, decimal::sub(latest_size, position.position_size))
        } else {
            (!long, decimal::sub(position.position_size, latest_size))
        };

        sdecimal::from_decimal(has_profit, delta)
    }

    public fun check_holding_duration<C>(
        position: &Position<C>,
        delta_size: &SDecimal,
        timestamp: u64,
    ): bool {
        !sdecimal::is_positive(delta_size)
            || position.open_timestamp
                + position.config.min_holding_duration <= timestamp
    }

    public fun check_leverage(
        config: &PositionConfig,
        collateral_value: Decimal,
        position_amount: u64,
        index_price: &AggPrice,
    ): bool {
        let max_size = decimal::mul_with_u64(
            collateral_value,
            config.max_leverage,
        );
        let latest_size = agg_price::coins_to_value(
            index_price,
            position_amount,
        );

        decimal::ge(&max_size, &latest_size)
    }

    public fun check_liquidation(
        config: &PositionConfig,
        collateral_value: Decimal,
        delta_size: &SDecimal,
    ): bool {
        if (sdecimal::is_positive(delta_size)) {
            false
        } else {
            decimal::le(
                &decimal::mul_with_rate(
                    collateral_value,
                    config.liquidation_threshold,
                ),
                &sdecimal::value(delta_size),
            )
        }
    }

    // Helper function to calculate instant exit fee based on holding duration
    fun calculate_instant_exit_fee(
        decrease_size: Decimal,
        holding_duration: u64,
        config: &PositionInstantExitFeeConfig,
        settled_delta_size: SDecimal,
    ): (Decimal, u8) {
        // Charge only when trader is at profit (pre-fee settled_delta_size is positive).
        if (!sdecimal::is_positive(&settled_delta_size)) {
            return (decimal::zero(), 0)
        };

        // Check tier 1 (shortest duration, highest fee)
        if (config.instant_exit_tier_1_fee_enabled && 
            holding_duration <= config.instant_exit_tier_1_duration_threshold) {
            let fee = decimal::mul_with_rate(decrease_size, config.instant_exit_tier_1_fee_bps);
            return (fee, 1)
        };

        // Check tier 2 (medium duration, medium fee)
        if (config.instant_exit_tier_2_fee_enabled && 
            holding_duration <= config.instant_exit_tier_2_duration_threshold) {
            let fee = decimal::mul_with_rate(decrease_size, config.instant_exit_tier_2_fee_bps);
            return (fee, 2)
        };

        // Check tier 3 (longest duration, lowest fee)
        if (config.instant_exit_tier_3_fee_enabled && 
            holding_duration <= config.instant_exit_tier_3_duration_threshold) {
            let fee = decimal::mul_with_rate(decrease_size, config.instant_exit_tier_3_fee_bps);
            return (fee, 3)
        };

        // No instant exit fee applies
        (decimal::zero(), 0)
    }

    #[test_only]
    public(friend) fun test_position_config(): PositionConfig {
        PositionConfig {
            max_leverage: 100,
            min_holding_duration: 30, // 30 seconds
            max_reserved_multiplier: 10, // 10
            min_collateral_value: decimal::from_u64(10), // 10 USD
            open_fee_bps: rate::from_raw(1_000_000_000_000_000), // 0.1%
            decrease_fee_bps: rate::from_raw(1_000_000_000_000_000), // 0.01%
            liquidation_threshold: rate::from_percent(95), // 95%,
            liquidation_bonus: rate::from_percent(3), // 3%
        }
    }

    #[test_only]
    public(friend) fun test_fresh_position<C>(): Position<C> {
        Position {
            closed: false,
            config: test_position_config(),
            open_timestamp: 0,
            position_amount: 1_000_000_000, // 1 Coin
            position_size: decimal::from_u64(1_000), // 1000 USD
            reserving_fee_amount: decimal::zero(),
            funding_fee_value: sdecimal::zero(),
            last_reserving_rate: rate::from_percent(1), // 1%
            last_funding_rate: srate::from_rate(false, rate::from_percent(1)), // -1%
            reserved: balance::create_for_testing(100_000_000_000), // 100 Coin
            collateral: balance::create_for_testing(10_000_000_000), // 10 Coin
        }
    }
}
