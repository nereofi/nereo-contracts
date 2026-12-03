// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {NereoVault} from "../src/NereoVault.sol";

contract MockNUSD is ERC20 {
    constructor() ERC20("NEREO USD", "nUSD") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract NereoVaultTest is Test {
    MockNUSD nusd;
    NereoVault core;
    NereoVault boost;

    address owner = makeAddr("owner");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    function setUp() public {
        nusd = new MockNUSD();
        core = new NereoVault(IERC20(address(nusd)), "Staked nUSD", "snUSD", owner, 0);
        boost = new NereoVault(IERC20(address(nusd)), "Boosted nUSD", "bnUSD", owner, 30 days);
        address[3] memory who = [alice, bob, owner];
        for (uint256 i; i < 3; i++) {
            nusd.mint(who[i], 1_000_000e18);
            vm.startPrank(who[i]);
            nusd.approve(address(core), type(uint256).max);
            nusd.approve(address(boost), type(uint256).max);
            vm.stopPrank();
        }
        vm.warp(1_700_000_000);
    }

    function test_metadata() public view {
        assertEq(core.symbol(), "snUSD");
        assertEq(core.asset(), address(nusd));
        assertEq(core.decimals(), 24); // 18 + offset 6
        assertEq(core.lockDuration(), 0);
        assertEq(boost.lockDuration(), 30 days);
    }

    function test_depositWithdraw_noYield_roundTrips() public {
        vm.startPrank(alice);
        uint256 shares = core.deposit(100e18, alice);
        assertEq(core.convertToAssets(shares), 100e18);
        uint256 out = core.redeem(shares, alice, alice);
        vm.stopPrank();
        assertEq(out, 100e18);
        assertEq(nusd.balanceOf(alice), 1_000_000e18);
    }

    function test_rewards_vestLinearly() public {
        vm.prank(alice);
        uint256 shares = core.deposit(1000e18, alice);

        vm.prank(owner);
        core.addRewards(70e18);
        assertEq(core.totalAssets(), 1000e18, "nothing vested at t0");
        assertEq(core.rewardRate(), uint256(70e18) / 7 days);

        vm.warp(block.timestamp + 1 days);
        assertApproxEqAbs(core.totalAssets(), 1010e18, 1e6);

        vm.warp(block.timestamp + 6 days);
        assertEq(core.totalAssets(), 1070e18);
        assertEq(core.rewardRate(), 0);

        vm.prank(alice);
        uint256 out = core.redeem(shares, alice, alice);
        assertApproxEqAbs(out, 1070e18, 1e6);
    }

    function test_rewards_cannotBeSniped() public {
        vm.prank(alice);
        core.deposit(1000e18, alice);
        vm.prank(owner);
        core.addRewards(100e18);

        // Bob deposits right after the top-up and leaves an hour later: earns ~1/168 of half.
        vm.startPrank(bob);
        uint256 s = core.deposit(1000e18, bob);
        vm.warp(block.timestamp + 1 hours);
        uint256 out = core.redeem(s, bob, bob);
        vm.stopPrank();
        assertLt(out - 1000e18, 0.4e18);
    }

    function test_addRewards_rollsUnvested() public {
        vm.prank(alice);
        core.deposit(1000e18, alice);
        vm.startPrank(owner);
        core.addRewards(70e18);
        vm.warp(block.timestamp + 3.5 days);
        core.addRewards(10e18);
        vm.stopPrank();
        assertEq(core.vestingAmount(), 45e18);
        assertEq(core.totalAssets(), 1035e18);
        vm.warp(block.timestamp + 7 days);
        assertEq(core.totalAssets(), 1080e18);
    }

    function test_onlyOwnerAdmin() public {
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        core.addRewards(1e18);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        core.setDepositsPaused(true);
        vm.stopPrank();
    }

    function test_addRewards_zeroReverts() public {
        vm.prank(owner);
        vm.expectRevert(NereoVault.ZeroAmount.selector);
        core.addRewards(0);
    }

    function test_pause_blocksDepositsNotWithdrawals() public {
        vm.prank(alice);
        uint256 s = core.deposit(100e18, alice);
        vm.prank(owner);
        core.setDepositsPaused(true);
        assertEq(core.maxDeposit(alice), 0);

        vm.startPrank(alice);
        vm.expectRevert();
        core.deposit(1e18, alice);
        core.redeem(s, alice, alice);
        vm.stopPrank();
    }

    function test_boost_lockEnforced() public {
        vm.startPrank(alice);
        uint256 s = boost.deposit(100e18, alice);
        assertEq(boost.maxRedeem(alice), 0);
        // maxRedeem is 0 while locked, so ERC-4626's own check fires first...
        vm.expectRevert();
        boost.redeem(s, alice, alice);
        // ...and our Locked guard backs it up for 0-share redemptions too.
        vm.expectRevert(abi.encodeWithSelector(NereoVault.Locked.selector, block.timestamp + 30 days));
        boost.redeem(0, alice, alice);

        vm.warp(block.timestamp + 30 days);
        assertEq(boost.maxRedeem(alice), s);
        boost.redeem(s, alice, alice);
        vm.stopPrank();
    }

    function test_boost_sharesNonTransferable() public {
        vm.startPrank(alice);
        uint256 s = boost.deposit(100e18, alice);
        vm.expectRevert(NereoVault.NonTransferable.selector);
        boost.transfer(bob, s);
        vm.stopPrank();
    }

    function test_boost_cannotResetSomeoneElsesLock() public {
        vm.prank(bob);
        vm.expectRevert(NereoVault.ReceiverMustBeCaller.selector);
        boost.deposit(1, alice);
    }

    function test_core_sharesTransferable() public {
        vm.startPrank(alice);
        uint256 s = core.deposit(100e18, alice);
        core.transfer(bob, s);
        vm.stopPrank();
        assertEq(core.balanceOf(bob), s);
    }

    function test_rescue_cannotTakeNusd() public {
        vm.prank(alice);
        core.deposit(100e18, alice);
        vm.prank(owner);
        vm.expectRevert(NereoVault.CannotRescueAsset.selector);
        core.rescue(IERC20(address(nusd)), owner, 1);
    }

    function test_rescue_otherToken() public {
        MockNUSD other = new MockNUSD();
        other.mint(address(core), 5e18);
        vm.prank(owner);
        core.rescue(IERC20(address(other)), owner, 5e18);
        assertEq(other.balanceOf(owner), 5e18);
    }

    function test_renounceDisabled() public {
        vm.prank(owner);
        vm.expectRevert();
        core.renounceOwnership();
        assertEq(core.owner(), owner);
    }

    function test_lockTooLongReverts() public {
        vm.expectRevert(NereoVault.LockTooLong.selector);
        new NereoVault(IERC20(address(nusd)), "x", "x", owner, 366 days);
    }

    function test_inflationAttack_uneconomic() public {
        // Attacker deposits 1 wei then donates 10k nUSD to try to round the victim down to 0 shares.
        vm.startPrank(bob);
        core.deposit(1, bob);
        nusd.transfer(address(core), 10_000e18);
        vm.stopPrank();
        vm.prank(alice);
        uint256 s = core.deposit(1000e18, alice);
        assertGt(s, 0);
        // Victim keeps nearly all value.
        assertApproxEqRel(core.convertToAssets(s), 1000e18, 0.001e18);
    }

    function testFuzz_depositRedeem_neverProfitsWithoutYield(uint256 a, uint256 b) public {
        a = bound(a, 1, 500_000e18);
        b = bound(b, 1, 500_000e18);
        vm.prank(alice);
        core.deposit(a, alice);
        vm.startPrank(bob);
        uint256 s = core.deposit(b, bob);
        uint256 out = core.redeem(s, bob, bob);
        vm.stopPrank();
        assertLe(out, b);
    }
}
