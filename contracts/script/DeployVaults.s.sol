// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {NereoVault} from "../src/NereoVault.sol";

/// Deploys the two nUSD vaults on Elysium. OWNER owns them from block one (no hand-over step),
/// so the deployer key has no power over them afterwards.
///
/// env:
///   OWNER       owner of both vaults (your main wallet or a multisig) — required
///   NUSD        nUSD address (default: the live one)
///   BOOST_DAYS  Boost vault lock in days (default 30)
contract DeployVaults is Script {
    address constant ELYSIUM_NUSD = 0xb3F9C2Ee8387Aee6046a32F8d46770135bb85B13;

    function run() external {
        address owner = vm.envAddress("OWNER");
        address nusd = vm.envOr("NUSD", ELYSIUM_NUSD);
        uint256 boostDays = vm.envOr("BOOST_DAYS", uint256(30));

        vm.startBroadcast();
        NereoVault core = new NereoVault(IERC20(nusd), "Staked nUSD", "snUSD", owner, 0);
        NereoVault boost = new NereoVault(IERC20(nusd), "Boosted nUSD", "bnUSD", owner, boostDays * 1 days);
        vm.stopBroadcast();

        console2.log("CoreVault  (snUSD)", address(core));
        console2.log("BoostVault (bnUSD)", address(boost));
        console2.log("owner", owner);
    }
}
