#[test_only]
module sudo_core::position_tests {
    use sui::test_utils;

    use sudo_core::rate;
    use sudo_core::srate;
    use sudo_core::decimal;
    use sudo_core::sdecimal;
    use sudo_core::position;

    struct T has drop {}

    #[test]
    fun test_compute_reserving_fee_amount() {
        let position = position::test_fresh_position<T>();

        // fee rate: 1% -> 2%
        let reserving_rate = rate::from_percent(2);
        // fee = 0 + (2% - 1%) * 100 = 1
        let fee = position::compute_reserving_fee_amount(
            &position,
            reserving_rate,
        );
        assert!(decimal::eq(&fee, &decimal::from_u64(1_000_000_000)), 0);

        test_utils::destroy(position);
    }

    #[test]
    fun test_compute_funding_fee_value() {
        let position = position::test_fresh_position<T>();

        // acc fee rate: -1% -> 2%
        let funding_rate = srate::from_rate(true, rate::from_percent(2));
        // fee = 0 + (2% - (-1%)) * 1000 = 30 USD
        let fee = position::compute_funding_fee_value(
            &position,
            funding_rate,
        );
        assert!(sdecimal::eq(&fee, &sdecimal::from_decimal(true, decimal::from_u64(30))), 0);

        // acc fee rate: -1% -> -2%
        let funding_rate = srate::from_rate(false, rate::from_percent(2));
        // fee = 0 + (-2% - (-1%)) * 1000 = -10 USD
        let fee = position::compute_funding_fee_value(
            &position,
            funding_rate,
        );
        assert!(sdecimal::eq(&fee, &sdecimal::from_decimal(false, decimal::from_u64(10))), 1);

        test_utils::destroy(position);
    }
}
