module sudo_core::fee {
    use sui::object::{Self, UID};
    use sui::tx_context::{Self, TxContext};
    use sudo_core::rate::{Self, Rate};

    friend sudo_core::market;

    // === Errors ===
    const ERR_INVALID_FEE_RATE: u64 = 1001;
    const ERR_INVALID_FEE_COLLECTOR: u64 = 1002;

    // `FeeConfig` is a struct that contains the fee rate.
    struct FeeConfig has key, store {
        // The ID of the fee config.
        id: UID,
        // `fee_rate` is designed to be unique for each fee holder,
        // which supports modifying in future.
        fee_rate: Rate,

        // `fee_collector` is the address that collects the fee.
        fee_collector: address,
    }

    // Create a new `FeeConfig`.
    public(friend) fun new_fee_config(
        fee_rate: Rate,
        fee_collector: address,
        ctx: &mut TxContext,
    ): FeeConfig {
        let one = rate::one();
        let zero = rate::zero();
        assert!(rate::lt(&fee_rate, &one), ERR_INVALID_FEE_RATE);
        assert!(rate::gt(&fee_rate, &zero), ERR_INVALID_FEE_RATE);
        assert!(fee_collector != @0x0, ERR_INVALID_FEE_COLLECTOR);
        FeeConfig {
            id: object::new(ctx),
            fee_rate,
            fee_collector,
        }
    }

    // Set a `FeeConfig`.
    public(friend) fun set_fee_config_rate(
        fee_config: &mut FeeConfig,
        fee_rate: Rate,
        fee_collector: address,
    ) {
        fee_config.fee_rate = fee_rate;
        fee_config.fee_collector = fee_collector;
    }

    // Get the fee rate.
    public fun get_fee_rate(fee_config: &FeeConfig): Rate {
        fee_config.fee_rate
    }

    // Get the fee collector.
    public fun get_fee_collector(fee_config: &FeeConfig): address {
        fee_config.fee_collector
    }

    // === LiquidationFeeConfig ===

    struct LiquidationFeeConfig has key, store {
        id: UID,
        fee_rate: Rate,
        fee_collector: address,
    }

    public(friend) fun new_liquidation_fee_config(
        fee_rate: Rate,
        fee_collector: address,
        ctx: &mut TxContext,
    ): LiquidationFeeConfig {
        let one = rate::one();
        assert!(rate::lt(&fee_rate, &one), ERR_INVALID_FEE_RATE);
        assert!(fee_collector != @0x0, ERR_INVALID_FEE_COLLECTOR);
        LiquidationFeeConfig {
            id: object::new(ctx),
            fee_rate,
            fee_collector,
        }
    }

    public(friend) fun set_liquidation_fee_config_rate(
        config: &mut LiquidationFeeConfig,
        fee_rate: Rate,
        fee_collector: address,
    ) {
        config.fee_rate = fee_rate;
        config.fee_collector = fee_collector;
    }

    public fun get_liquidation_fee_rate(config: &LiquidationFeeConfig): Rate {
        config.fee_rate
    }

    public fun get_liquidation_fee_collector(config: &LiquidationFeeConfig): address {
        config.fee_collector
    }
}
