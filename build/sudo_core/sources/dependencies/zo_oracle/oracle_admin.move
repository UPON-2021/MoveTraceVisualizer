module zo_oracle::oracle_admin {

    /// Admin capability - only holder can create registry and price feed configs
    public struct AdminCap has key, store {
        id: UID,
    }

    /// Initialize the module and create the admin capability
    /// This is called automatically when the module is published
    /// The AdminCap is transferred to the publisher
    fun init(ctx: &mut TxContext) {
        transfer::transfer(AdminCap {
            id: object::new(ctx),
        }, tx_context::sender(ctx));
    }

    // ============ Test Helpers ============

    #[test_only]
    /// Create an AdminCap for testing purposes
    public fun new_admin_cap_for_testing(ctx: &mut TxContext): AdminCap {
        AdminCap {
            id: object::new(ctx),
        }
    }

    #[test_only]
    /// Destroy an AdminCap after testing
    public fun destroy_admin_cap_for_testing(cap: AdminCap) {
        let AdminCap { id } = cap;
        object::delete(id);
    }
}

