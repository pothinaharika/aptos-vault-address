module SendMessage::vault {
    use std::signer;
    use std::error;
    use aptos_framework::coin;
    use aptos_framework::aptos_coin::AptosCoin;
    use aptos_framework::account;
    use aptos_framework::event;
    use aptos_std::table::{Self, Table};

    // Error codes
    const E_NOT_ADMIN: u64 = 1;
    const E_INSUFFICIENT_BALANCE: u64 = 2;
    const E_NO_ALLOCATION: u64 = 3;
    const E_VAULT_NOT_FOUND: u64 = 4;
    const E_INVALID_AMOUNT: u64 = 5;

    // Events
    struct TokensDepositedEvent has drop, store {
        amount: u64,
    }

    struct TokensAllocatedEvent has drop, store {
        recipient: address,
        amount: u64,
    }

    struct TokensClaimedEvent has drop, store {
        claimer: address,
        amount: u64,
    }

    struct TokensWithdrawnEvent has drop, store {
        amount: u64,
    }

    struct OwnershipTransferredEvent has drop, store {
        old_admin: address,
        new_admin: address,
    }

    // Main vault resource
    struct Vault has key {
        admin: address,
        vault_address: address,
        total_balance: u64,
        allocated_balance: u64,
        allocations: Table<address, u64>,
        tokens_deposited_events: event::EventHandle<TokensDepositedEvent>,
        tokens_allocated_events: event::EventHandle<TokensAllocatedEvent>,
        tokens_claimed_events: event::EventHandle<TokensClaimedEvent>,
        tokens_withdrawn_events: event::EventHandle<TokensWithdrawnEvent>,
        ownership_transferred_events: event::EventHandle<OwnershipTransferredEvent>,
    }

    // Vault signer capability for creating resource accounts
    struct VaultSignerCapability has key {
        cap: account::SignerCapability,
    }

    // Initialize the vault
    public entry fun init_vault(admin: &signer) {
        let admin_address = signer::address_of(admin);
        
        // Create resource account for the vault
        let (vault_signer, signer_cap) = account::create_resource_account(admin, b"vault");
        let vault_address = signer::address_of(&vault_signer);

        // Store the signer capability
        move_to(admin, VaultSignerCapability {
            cap: signer_cap,
        });

        // Initialize the vault
        move_to(&vault_signer, Vault {
            admin: admin_address,
            vault_address,
            total_balance: 0,
            allocated_balance: 0,
            allocations: table::new(),
            tokens_deposited_events: account::new_event_handle<TokensDepositedEvent>(&vault_signer),
            tokens_allocated_events: account::new_event_handle<TokensAllocatedEvent>(&vault_signer),
            tokens_claimed_events: account::new_event_handle<TokensClaimedEvent>(&vault_signer),
            tokens_withdrawn_events: account::new_event_handle<TokensWithdrawnEvent>(&vault_signer),
            ownership_transferred_events: account::new_event_handle<OwnershipTransferredEvent>(&vault_signer),
        });

        // Register the vault for AptosCoin
        coin::register<AptosCoin>(&vault_signer);
    }

    // Deposit tokens into the vault
    public entry fun deposit_tokens(admin: &signer, vault_address: address, amount: u64) acquires Vault {
        assert!(amount > 0, error::invalid_argument(E_INVALID_AMOUNT));
        
        let vault = borrow_global_mut<Vault>(vault_address);
        assert!(vault.admin == signer::address_of(admin), error::permission_denied(E_NOT_ADMIN));
        
        coin::transfer<AptosCoin>(admin, vault_address, amount);
        vault.total_balance = vault.total_balance + amount;
        
        event::emit_event(&mut vault.tokens_deposited_events, TokensDepositedEvent { amount });
    }

    // Allocate tokens to a recipient
    public entry fun allocate_tokens(admin: &signer, vault_address: address, recipient: address, amount: u64) acquires Vault {
        assert!(amount > 0, error::invalid_argument(E_INVALID_AMOUNT));
        
        let vault = borrow_global_mut<Vault>(vault_address);
        assert!(vault.admin == signer::address_of(admin), error::permission_denied(E_NOT_ADMIN));
        
        let available_balance = vault.total_balance - vault.allocated_balance;
        assert!(available_balance >= amount, error::invalid_state(E_INSUFFICIENT_BALANCE));
        
        vault.allocated_balance = vault.allocated_balance + amount;
        
        if (table::contains(&vault.allocations, recipient)) {
            let current_allocation = table::borrow_mut(&mut vault.allocations, recipient);
            *current_allocation = *current_allocation + amount;
        } else {
            table::add(&mut vault.allocations, recipient, amount);
        };
        
        event::emit_event(&mut vault.tokens_allocated_events, TokensAllocatedEvent { recipient, amount });
    }

    // Claim allocated tokens
    public entry fun claim_tokens(claimer: &signer, vault_address: address) acquires Vault, VaultSignerCapability {
        let claimer_address = signer::address_of(claimer);
        let vault = borrow_global_mut<Vault>(vault_address);
        
        assert!(table::contains(&vault.allocations, claimer_address), error::not_found(E_NO_ALLOCATION));
        
        let allocated_amount = table::remove(&mut vault.allocations, claimer_address);
        vault.allocated_balance = vault.allocated_balance - allocated_amount;
        vault.total_balance = vault.total_balance - allocated_amount;
        
        let vault_signer = create_vault_signer(vault.admin);
        coin::transfer<AptosCoin>(&vault_signer, claimer_address, allocated_amount);
        
        event::emit_event(&mut vault.tokens_claimed_events, TokensClaimedEvent { 
            claimer: claimer_address, 
            amount: allocated_amount 
        });
    }

    // Withdraw unallocated tokens
    public entry fun withdraw_tokens(admin: &signer, vault_address: address, amount: u64) acquires Vault, VaultSignerCapability {
        assert!(amount > 0, error::invalid_argument(E_INVALID_AMOUNT));
        
        let vault = borrow_global_mut<Vault>(vault_address);
        let admin_address = signer::address_of(admin);
        assert!(vault.admin == admin_address, error::permission_denied(E_NOT_ADMIN));
        
        let available_balance = vault.total_balance - vault.allocated_balance;
        assert!(available_balance >= amount, error::invalid_state(E_INSUFFICIENT_BALANCE));
        
        vault.total_balance = vault.total_balance - amount;
        
        let vault_signer = create_vault_signer(admin_address);
        coin::transfer<AptosCoin>(&vault_signer, admin_address, amount);
        
        event::emit_event(&mut vault.tokens_withdrawn_events, TokensWithdrawnEvent { amount });
    }

    // Transfer ownership of the vault (Bonus feature)
    public entry fun transfer_ownership(admin: &signer, vault_address: address, new_admin: address) acquires Vault {
        let vault = borrow_global_mut<Vault>(vault_address);
        let admin_address = signer::address_of(admin);
        assert!(vault.admin == admin_address, error::permission_denied(E_NOT_ADMIN));
        
        let old_admin = vault.admin;
        vault.admin = new_admin;
        
        event::emit_event(&mut vault.ownership_transferred_events, OwnershipTransferredEvent { 
            old_admin, 
            new_admin 
        });
    }

    // Helper function to create vault signer
    fun create_vault_signer(admin_address: address): signer acquires VaultSignerCapability {
        let vault_signer_cap = &borrow_global<VaultSignerCapability>(admin_address).cap;
        account::create_signer_with_capability(vault_signer_cap)
    }

    // View functions
    #[view]
    public fun get_vault_balance(vault_address: address): u64 acquires Vault {
        assert!(exists<Vault>(vault_address), error::not_found(E_VAULT_NOT_FOUND));
        borrow_global<Vault>(vault_address).total_balance
    }

    #[view]
    public fun get_allocated_balance(vault_address: address): u64 acquires Vault {
        assert!(exists<Vault>(vault_address), error::not_found(E_VAULT_NOT_FOUND));
        borrow_global<Vault>(vault_address).allocated_balance
    }

    #[view]
    public fun get_available_balance(vault_address: address): u64 acquires Vault {
        assert!(exists<Vault>(vault_address), error::not_found(E_VAULT_NOT_FOUND));
        let vault = borrow_global<Vault>(vault_address);
        vault.total_balance - vault.allocated_balance
    }

    #[view]
    public fun get_user_allocation(vault_address: address, user: address): u64 acquires Vault {
        assert!(exists<Vault>(vault_address), error::not_found(E_VAULT_NOT_FOUND));
        let vault = borrow_global<Vault>(vault_address);
        if (table::contains(&vault.allocations, user)) {
            *table::borrow(&vault.allocations, user)
        } else {
            0
        }
    }

    #[view]
    public fun get_vault_admin(vault_address: address): address acquires Vault {
        assert!(exists<Vault>(vault_address), error::not_found(E_VAULT_NOT_FOUND));
        borrow_global<Vault>(vault_address).admin
    }

    #[view]
    public fun vault_exists(vault_address: address): bool {
        exists<Vault>(vault_address)
    }
}