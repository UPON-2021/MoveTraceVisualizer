module sudo_core::funding {
    use sui::clock::{Self, Clock};
    use sui::tx_context::{TxContext};
    use sui::object::{Self, UID};

    use sudo_core::rate;
    use sudo_core::srate::{Self, SRate};
    use sudo_core::decimal::{Self, Decimal};
    use sudo_core::sdecimal::{Self, SDecimal};
    use sudo_core::model::{Self, OiFundingModel};
    use sudo_core::pool::{Self, Symbol};

    friend sudo_core::market;

    /// `FundingStateKey` is a identifier for funding state.
    struct FundingStateKey<phantom I> has copy, drop, store {}

    /// `FundingState` contains all funding related state for a symbol.
    struct FundingState has key, store {
        id: UID,
        enabled: bool,
        last_update: u64,
        model: OiFundingModel,
    }

    struct SymbolsFundingResult has copy, drop {
        long_acc_funding_rate: SRate,
        long_unrealised_funding_fee_value: SDecimal,
        short_acc_funding_rate: SRate,
        short_unrealised_funding_fee_value: SDecimal,
        timestamp: u64,
    }

    /// `new_funding_state_key` is a function to create a new funding state key.
    public(friend) fun new_funding_state_key<I>(): FundingStateKey<I> {
        FundingStateKey<I> {}
    }

    /// `is_enabled` is a function to check if the funding state is enabled.
    public(friend) fun is_enabled(state: &FundingState): bool {
        state.enabled
    }

    /// `create_funding_state` is a function to create a funding state.
    public(friend) fun create_funding_state<I>(
        c: &Clock,
        multiplier: u256,
        exponent: u256,
        max_rate: u128,
        ctx: &mut TxContext,
    ): (FundingState, FundingStateKey<I>) {
        let state = FundingState {
            id: object::new(ctx),
            enabled: false,
            last_update: clock::timestamp_ms(c) / 1000,
            model: model::create_oi_funding_model(
                decimal::from_raw(multiplier),
                decimal::from_raw(exponent),
                rate::from_raw(max_rate),
                ctx,
            ),
        };
        (state, FundingStateKey<I> {})
    }

    /// `set_funding_state_enabled` is a function to set the funding state enabled.
    public(friend) fun set_funding_state_enabled(
        state: &mut FundingState,
        enabled: bool,
    ) {
        state.enabled = enabled;
    }

    /// `update_funding_model_params` is a function to update funding model parameters.
    public(friend) fun update_funding_model_params(
        state: &mut FundingState,
        multiplier: u256,
        exponent: u256,
        max_rate: u128,
    ) {
        model::update_oi_funding_model(&mut state.model, multiplier, exponent, max_rate);
    }

    public(friend) fun compute_oi_funding(
        long_size: Decimal,
        long_acc_funding_rate: SRate,
        long_unrealised_funding_fee_value: SDecimal,
        short_size: Decimal,
        short_acc_funding_rate: SRate,
        short_unrealised_funding_fee_value: SDecimal,
        max_oi_long: Decimal,
        max_oi_short: Decimal,
        state: &FundingState,
        timestamp: u64,
    ): SymbolsFundingResult {
        let elapsed = timestamp - state.last_update;
        if (elapsed == 0) {
            return SymbolsFundingResult {
                long_acc_funding_rate: long_acc_funding_rate,
                long_unrealised_funding_fee_value: long_unrealised_funding_fee_value,
                short_acc_funding_rate: short_acc_funding_rate,
                short_unrealised_funding_fee_value: short_unrealised_funding_fee_value,
                timestamp: timestamp,
            }
        };

        // long oi > short oi, delta rate is positive
        // long oi < short oi, delta rate is negative
        let delta_rate = model::compute_oi_funding_rate_capped(
            &state.model,
            long_size,
            short_size,
            max_oi_long,
            max_oi_short,
            elapsed,
        );

        // update both long and short symbol
        let long_acc_funding_rate = srate::add(long_acc_funding_rate, delta_rate);
        let long_unrealised_funding_fee_value = sdecimal::add(
            long_unrealised_funding_fee_value,
            sdecimal::from_decimal(
                srate::is_positive(&delta_rate),
                decimal::mul_with_rate(long_size, srate::value(&delta_rate)),
            ),
        );

        let short_delta_rate = srate::negate(delta_rate);
        let short_acc_funding_rate = srate::add(short_acc_funding_rate, short_delta_rate);
        let short_unrealised_funding_fee_value = sdecimal::add(
            short_unrealised_funding_fee_value,
            sdecimal::from_decimal(
                srate::is_positive(&short_delta_rate),
                decimal::mul_with_rate(short_size, srate::value(&short_delta_rate)),
            ),
        );

        SymbolsFundingResult {
            long_acc_funding_rate: long_acc_funding_rate,
            long_unrealised_funding_fee_value: long_unrealised_funding_fee_value,
            short_acc_funding_rate: short_acc_funding_rate,
            short_unrealised_funding_fee_value: short_unrealised_funding_fee_value,
            timestamp: timestamp,
        }
    }

    public(friend) fun refresh_symbol_oi_funding(
        result: SymbolsFundingResult,
        symbol: &mut Symbol,
        is_long: bool,
    ) {
        let acc_funding_rate = if (is_long) {
            result.long_acc_funding_rate
        } else {
            result.short_acc_funding_rate
        };
        let unrealised_funding_fee_value = if (is_long) {
            result.long_unrealised_funding_fee_value
        } else {
            result.short_unrealised_funding_fee_value
        };
        pool::set_symbol_by_funding_state(
            symbol,
            acc_funding_rate,
            unrealised_funding_fee_value,
            result.timestamp,
        );
    }

    public(friend) fun set_funding_state_last_update(
        state: &mut FundingState,
        timestamp: u64,
    ) {
        state.last_update = timestamp;
    }
}