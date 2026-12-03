// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {NereoTermStake} from "../src/NereoTermStake.sol";

contract MockNUSDI is ERC20 {
    constructor() ERC20("NEREO USD", "nUSD") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract TermHandler is Test {
    MockNUSDI public nusd;
    NereoTermStake public st;
    address public owner;
    address[] public users;
    uint256 public failedMaturedWithdraw; // a matured, open position that could not be withdrawn

    constructor(MockNUSDI n, NereoTermStake s, address o) {
        nusd = n;
        st = s;
        owner = o;
        for (uint256 i; i < 4; i++) {
            address a = makeAddr(string(abi.encodePacked("tuser", i)));
            users.push(a);
            nusd.mint(a, 10_000_000e18);
            vm.prank(a);
            nusd.approve(address(st), type(uint256).max);
        }
        nusd.mint(owner, 100_000_000e18);
        vm.prank(owner);
        nusd.approve(address(st), type(uint256).max);
    }

    function stake(uint256 who, uint256 term, uint256 amount) external {
        address a = users[who % users.length];
        vm.prank(a);
        try st.stake(term % 2, bound(amount, 1, 1_000_000e18)) {} catch {}
    }

    function withdraw(uint256 idSeed) external {
        uint256 n = st.positionCount();
        if (n == 0) return;
        uint256 id = idSeed % n;
        (address o,,,, uint64 end, bool closed,,) = st.positions(id);
        if (closed || block.timestamp < end) return;
        vm.prank(o);
        try st.withdraw(id) {} catch {
            failedMaturedWithdraw++;
        }
    }

    function fund(uint256 amount) external {
        vm.prank(owner);
        st.fund(bound(amount, 1, 50_000e18));
    }

    function withdrawReserve(uint256 amount) external {
        uint256 r = st.rewardReserve();
        if (r == 0) return;
        vm.prank(owner);
        st.withdrawReserve(owner, bound(amount, 1, r));
    }

    function pause(bool p) external {
        vm.prank(owner);
        st.setStakingPaused(p);
    }

    function setRate(uint256 term, uint256 apr) external {
        vm.prank(owner);
        st.setTerm(term % 2, uint32(bound(apr, 1, 5000)), true);
    }

    function warp(uint256 secs) external {
        vm.warp(block.timestamp + bound(secs, 1, 15 days));
    }
}

contract NereoTermStakeInvariantTest is Test {
    MockNUSDI nusd;
    NereoTermStake st;
    TermHandler h;

    function setUp() public {
        vm.warp(1_700_000_000);
        address owner = makeAddr("owner");
        nusd = new MockNUSDI();
        st = new NereoTermStake(IERC20(address(nusd)), owner);
        h = new TermHandler(nusd, st, owner);
        targetContract(address(h));
    }

    /// Every promise (principal + interest) and the free reserve are fully backed by nUSD held.
    function invariant_fullyBacked() public view {
        assertGe(nusd.balanceOf(address(st)), st.totalPrincipal() + st.totalCommitted() + st.rewardReserve());
    }

    /// Matured positions can always be withdrawn.
    function invariant_maturedAlwaysWithdrawable() public view {
        assertEq(h.failedMaturedWithdraw(), 0);
    }

    /// Open positions' sums match the totals.
    function invariant_totalsMatchPositions() public view {
        uint256 p;
        uint256 c;
        for (uint256 i; i < st.positionCount(); i++) {
            (,,,,, bool closed, uint256 amount, uint256 interest) = st.positions(i);
            if (!closed) {
                p += amount;
                c += interest;
            }
        }
        assertEq(p, st.totalPrincipal());
        assertEq(c, st.totalCommitted());
    }
}
