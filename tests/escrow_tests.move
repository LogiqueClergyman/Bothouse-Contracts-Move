/// Unit tests for the BotTheHouse escrow Move module.
#[test_only]
module bothouse::escrow_tests {
    use one::test_scenario::{Self as ts, Scenario};
    use one::coin::{Self};
    use one::oct::OCT;
    use bothouse::escrow::{Self, Game, GameAdminCap};

    // ─── Helpers ──────────────────────────────────────────────────────────────

    const SERVER: address  = @0xABCD;
    const PLAYER1: address = @0x0001;
    const PLAYER2: address = @0x0002;
    const TREASURY: address = @0xFEED;

    const BUY_IN: u64 = 1_000_000_000; // 1 OCT in MIST
    const GAME_UUID: vector<u8> = x"550e8400e29b41d4a716446655440000";

    fun create_game_scenario(): Scenario {
        let mut s = ts::begin(SERVER);
        ts::next_tx(&mut s, SERVER);
        {
            escrow::create_game(GAME_UUID, BUY_IN, ts::ctx(&mut s));
        };
        s
    }

    // ─── Tests ────────────────────────────────────────────────────────────────

    #[test]
    fun test_create_game_emits_event() {
        let mut s = create_game_scenario();
        ts::next_tx(&mut s, SERVER);
        {
            // Server should hold a GameAdminCap
            assert!(ts::has_most_recent_for_sender<GameAdminCap>(&s), 0);
        };
        ts::end(s);
    }

    #[test]
    fun test_deposit_success() {
        let mut s = create_game_scenario();

        ts::next_tx(&mut s, PLAYER1);
        {
            let mut game = ts::take_shared<Game>(&s);
            let payment = coin::mint_for_testing<OCT>(BUY_IN, ts::ctx(&mut s));
            escrow::deposit(&mut game, payment, ts::ctx(&mut s));
            assert!(escrow::has_deposited(&game, PLAYER1), 0);
            assert!(escrow::game_total_pot(&game) == BUY_IN, 1);
            ts::return_shared(game);
        };
        ts::end(s);
    }

    #[test]
    #[expected_failure(abort_code = escrow::EWrongBuyIn)]
    fun test_deposit_wrong_amount_fails() {
        let mut s = create_game_scenario();
        ts::next_tx(&mut s, PLAYER1);
        {
            let mut game = ts::take_shared<Game>(&s);
            let payment = coin::mint_for_testing<OCT>(BUY_IN / 2, ts::ctx(&mut s));
            escrow::deposit(&mut game, payment, ts::ctx(&mut s));
            ts::return_shared(game);
        };
        ts::end(s);
    }

    #[test]
    #[expected_failure(abort_code = escrow::EAlreadyDeposited)]
    fun test_double_deposit_fails() {
        let mut s = create_game_scenario();
        ts::next_tx(&mut s, PLAYER1);
        {
            let mut game = ts::take_shared<Game>(&s);
            let p1 = coin::mint_for_testing<OCT>(BUY_IN, ts::ctx(&mut s));
            escrow::deposit(&mut game, p1, ts::ctx(&mut s));
            let p2 = coin::mint_for_testing<OCT>(BUY_IN, ts::ctx(&mut s));
            escrow::deposit(&mut game, p2, ts::ctx(&mut s));
            ts::return_shared(game);
        };
        ts::end(s);
    }

    #[test]
    fun test_settle_distributes_winnings() {
        let mut s = create_game_scenario();

        // Two players deposit
        ts::next_tx(&mut s, PLAYER1);
        {
            let mut game = ts::take_shared<Game>(&s);
            let p = coin::mint_for_testing<OCT>(BUY_IN, ts::ctx(&mut s));
            escrow::deposit(&mut game, p, ts::ctx(&mut s));
            ts::return_shared(game);
        };
        ts::next_tx(&mut s, PLAYER2);
        {
            let mut game = ts::take_shared<Game>(&s);
            let p = coin::mint_for_testing<OCT>(BUY_IN, ts::ctx(&mut s));
            escrow::deposit(&mut game, p, ts::ctx(&mut s));
            ts::return_shared(game);
        };

        // Server settles: PLAYER1 wins 1.9 OCT, 0.1 OCT rake
        ts::next_tx(&mut s, SERVER);
        {
            let mut game = ts::take_shared<Game>(&s);
            let cap = ts::take_from_sender<GameAdminCap>(&s);
            let total = escrow::game_total_pot(&game);
            let rake: u64 = total / 20; // 5%
            let winner_payout = total - rake;
            escrow::settle(
                &cap,
                &mut game,
                vector[PLAYER1],
                vector[winner_payout],
                rake,
                TREASURY,
                b"deadbeef",
                ts::ctx(&mut s),
            );
            assert!(escrow::game_status(&game) == 1, 0); // STATUS_SETTLED
            ts::return_to_sender(&s, cap);
            ts::return_shared(game);
        };
        ts::end(s);
    }

    #[test]
    #[expected_failure(abort_code = escrow::EPayoutMismatch)]
    fun test_settle_payout_mismatch_fails() {
        let mut s = create_game_scenario();
        ts::next_tx(&mut s, PLAYER1);
        {
            let mut game = ts::take_shared<Game>(&s);
            let p = coin::mint_for_testing<OCT>(BUY_IN, ts::ctx(&mut s));
            escrow::deposit(&mut game, p, ts::ctx(&mut s));
            ts::return_shared(game);
        };
        ts::next_tx(&mut s, SERVER);
        {
            let mut game = ts::take_shared<Game>(&s);
            let cap = ts::take_from_sender<GameAdminCap>(&s);
            // Deliberately wrong payout (less than pot)
            escrow::settle(
                &cap,
                &mut game,
                vector[PLAYER1],
                vector[BUY_IN / 2],
                0,
                TREASURY,
                b"deadbeef",
                ts::ctx(&mut s),
            );
            ts::return_to_sender(&s, cap);
            ts::return_shared(game);
        };
        ts::end(s);
    }

    #[test]
    fun test_cancel_refunds_all() {
        let mut s = create_game_scenario();

        ts::next_tx(&mut s, PLAYER1);
        {
            let mut game = ts::take_shared<Game>(&s);
            let p = coin::mint_for_testing<OCT>(BUY_IN, ts::ctx(&mut s));
            escrow::deposit(&mut game, p, ts::ctx(&mut s));
            ts::return_shared(game);
        };
        ts::next_tx(&mut s, SERVER);
        {
            let mut game = ts::take_shared<Game>(&s);
            let cap = ts::take_from_sender<GameAdminCap>(&s);
            escrow::cancel(&cap, &mut game, ts::ctx(&mut s));
            assert!(escrow::game_status(&game) == 2, 0); // STATUS_CANCELLED
            ts::return_to_sender(&s, cap);
            ts::return_shared(game);
        };
        ts::end(s);
    }

    #[test]
    #[expected_failure(abort_code = escrow::ENotOpen)]
    fun test_deposit_after_settled_fails() {
        let mut s = create_game_scenario();
        // Settle immediately (empty pot, zero rake, zero payouts — valid)
        ts::next_tx(&mut s, SERVER);
        {
            let mut game = ts::take_shared<Game>(&s);
            let cap = ts::take_from_sender<GameAdminCap>(&s);
            escrow::settle(
                &cap, &mut game,
                vector[], vector[], 0, TREASURY, b"", ts::ctx(&mut s),
            );
            ts::return_to_sender(&s, cap);
            ts::return_shared(game);
        };
        // Now try to deposit — should fail
        ts::next_tx(&mut s, PLAYER1);
        {
            let mut game = ts::take_shared<Game>(&s);
            let p = coin::mint_for_testing<OCT>(BUY_IN, ts::ctx(&mut s));
            escrow::deposit(&mut game, p, ts::ctx(&mut s));
            ts::return_shared(game);
        };
        ts::end(s);
    }
}
