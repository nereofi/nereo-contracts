// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {NereoTermStake} from "../src/NereoTermStake.sol";

/// Fixed-rate nUSD staking (7 days 3.70%, 30 days 5.50%). OWNER owns it from block one.
contract DeployTermStake is Script {
    address constant ELYSIUM_NUSD = 0xb3F9C2Ee8387Aee6046a32F8d46770135bb85B13;

    function run() external {
        address owner = vm.envAddress("OWNER");
        address nusd = vm.envOr("NUSD", ELYSIUM_NUSD);
        vm.startBroadcast();
        NereoTermStake st = new NereoTermStake(IERC20(nusd), owner);
        vm.stopBroadcast();
        console2.log("NereoTermStake", address(st));
        console2.log("owner", owner);
    }
}
