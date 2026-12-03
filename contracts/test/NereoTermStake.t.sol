// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {NereoTermStake} from "../src/NereoTermStake.sol";

contract MockNUSDT is ERC20 {
    constructor() ERC20("NEREO USD", "nUSD") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract NereoTermStakeTest is Test {
    MockNUSDT nusd;
    NereoTermStake st;
    address owner = makeAddr("owner");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    function setUp() public {
        vm.warp(1_700_000_000);
        nusd = new MockNUSDT();
        st = new NereoTermStake(IERC20(address(nusd)), owner);
        address[3] memory who = [alice, bob, owner];
        for (uint256 i; i < 3; i++) {
            nusd.mint(who[i], 1_000_000e18);
            vm.prank(who[i]);
            nusd.approve(address(st), type(uint256).max);
        }
        vm.prank(owner);
        st.fund(100e18);
    }

    function test_defaultTerms() public view {
        assertEq(st.termCount(), 2);
        (uint64 d0, uint32 a0, bool on0) = st.terms(0);
        (uint64 d1, uint32 a1, bool on1) = st.terms(1);
        assertEq(d0, 7 days);
        assertEq(a0, 370);
        assertEq(d1, 30 days);
        assertEq(a1, 550);
        assertTrue(on0 && on1);
    }

    function test_quote_7d() public view {
        // 1000 × 3.7% × 7/365 = 0.709589...
        assertEq(st.quote(0, 1000e18), uint256(1000e18) * 370 * 7 days / (10_000 * 365 days));
        assertApproxEqAbs(st.quote(0, 1000e18), 0.7096e18, 0.0001e18);
    }

    function test_stake_thenWithdrawAtMaturity() public {
        vm.prank(alice);
        uint256 id = st.stake(1, 1000e18);
        uint256 interest = st.quote(1, 1000e18);
        assertEq(st.totalCommitted(), interest);
        assertEq(st.rewardReserve(), 100e18 - interest);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NereoTermStake.NotMatured.selector, uint64(block.timestamp + 30 days)));
        st.withdraw(id);

        vm.warp(block.timestamp + 30 days);
        uint256 before = nusd.balanceOf(alice);
        vm.prank(alice);
        st.withdraw(id);
        assertEq(nusd.balanceOf(alice) - before, 1000e18 + interest);
        assertEq(st.totalPrincipal(), 0);
        assertEq(st.totalCommitted(), 0);

        vm.prank(alice);
        vm.expectRevert(NereoTermStake.AlreadyClosed.selector);
        st.withdraw(id);
    }

    function test_interestStopsAtMaturity() public {
        vm.prank(alice);
        uint256 id = st.stake(0, 1000e18);
        vm.warp(block.timestamp + 400 days);
        uint256 before = nusd.balanceOf(alice);
        vm.prank(alice);
        st.withdraw(id);
        assertEq(nusd.balanceOf(alice) - before, 1000e18 + st.quote(0, 1000e18));
    }

    function test_reserveTooLow_refused() public {
        uint256 cap = st.capacity(1);
        vm.prank(alice);
        vm.expectRevert();
        st.stake(1, cap + 1e18);
        vm.prank(alice);
        st.stake(1, cap);
    }

    function test_onlyPositionOwnerWithdraws() public {
        vm.prank(alice);
        uint256 id = st.stake(0, 10e18);
        vm.warp(block.timestamp + 7 days);
        vm.prank(bob);
        vm.expectRevert(NereoTermStake.NotOwner.selector);
        st.withdraw(id);
    }

    function test_withdrawReserve_onlyUnallocated() public {
        vm.prank(alice);
        st.stake(1, 1000e18);
        uint256 free = st.rewardReserve();
        vm.startPrank(owner);
        vm.expectRevert();
        st.withdrawReserve(owner, free + 1);
        st.withdrawReserve(owner, free);
        vm.stopPrank();
        assertEq(st.rewardReserve(), 0);
        // Alice still gets paid in full.
        vm.warp(block.timestamp + 30 days);
        vm.prank(alice);
        st.withdraw(0);
    }

    function test_pause_blocksStakeNotWithdraw() public {
        vm.prank(alice);
        uint256 id = st.stake(0, 10e18);
        vm.prank(owner);
        st.setStakingPaused(true);
        assertEq(st.capacity(0), 0);
        vm.prank(alice);
        vm.expectRevert(NereoTermStake.StakingIsPaused.selector);
        st.stake(0, 10e18);
        vm.warp(block.timestamp + 7 days);
        vm.prank(alice);
        st.withdraw(id);
    }

    function test_setTerm_affectsOnlyNewStakes() public {
        vm.prank(alice);
        uint256 id = st.stake(0, 1000e18);
        uint256 old = st.quote(0, 1000e18);
        vm.prank(owner);
        st.setTerm(0, 1000, true);
        vm.warp(block.timestamp + 7 days);
        uint256 before = nusd.balanceOf(alice);
        vm.prank(alice);
        st.withdraw(id);
        assertEq(nusd.balanceOf(alice) - before, 1000e18 + old);
    }

    function test_disabledTermRefused() public {
        vm.prank(owner);
        st.setTerm(1, 550, false);
        vm.prank(alice);
        vm.expectRevert(NereoTermStake.BadTerm.selector);
        st.stake(1, 1e18);
    }

    function test_addTerm_limits() public {
        vm.startPrank(owner);
        st.addTerm(90 days, 800);
        assertEq(st.termCount(), 3);
        vm.expectRevert(NereoTermStake.BadTerm.selector);
        st.addTerm(366 days, 800);
        vm.expectRevert(NereoTermStake.BadTerm.selector);
        st.addTerm(7 days, 5001);
        vm.stopPrank();
    }

    function test_onlyOwnerAdmin() public {
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        st.withdrawReserve(alice, 1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        st.setStakingPaused(true);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        st.setTerm(0, 100, true);
        vm.stopPrank();
    }

    function test_rescue_cannotTakeNusd() public {
        vm.prank(owner);
        vm.expectRevert(NereoTermStake.CannotRescueNusd.selector);
        st.rescue(IERC20(address(nusd)), owner, 1);
    }

    function test_skim_addsDonationToReserve() public {
        nusd.mint(address(st), 5e18);
        st.skim();
        assertEq(st.rewardReserve(), 105e18);
    }

    function test_positionsOf() public {
        vm.startPrank(alice);
        st.stake(0, 1e18);
        st.stake(1, 2e18);
        vm.stopPrank();
        uint256[] memory ids = st.positionsOf(alice);
        assertEq(ids.length, 2);
        assertEq(ids[1], 1);
    }

    function test_renounceDisabled() public {
        vm.prank(owner);
        vm.expectRevert();
        st.renounceOwnership();
    }

    function testFuzz_alwaysSolvent(uint96 a, uint96 b, uint8 ta, uint8 tb) public {
        uint256 x = bound(a, 1, 500_000e18);
        uint256 y = bound(b, 1, 500_000e18);
        vm.prank(owner);
        st.fund(100_000e18);
        vm.prank(alice);
        try st.stake(ta % 2, x) {} catch {}
        vm.prank(bob);
        try st.stake(tb % 2, y) {} catch {}
        assertGe(
            nusd.balanceOf(address(st)), st.totalPrincipal() + st.totalCommitted() + st.rewardReserve()
        );
    }
}
