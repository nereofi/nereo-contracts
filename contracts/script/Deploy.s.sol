// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {NUSD} from "../src/NUSD.sol";
import {NUSDMinter} from "../src/NUSDMinter.sol";

/// Deploys nUSD + its USDC peg module on Elysium.
///
/// env:
///   USDC          USDC on Elysium (default 0xb47c4c8f73f009cc0c0d3f92b388d13e293f0b65)
///   OWNER         final owner, ideally a multisig (default: deployer)
///   FEE_RECIPIENT where fees go (default: OWNER)
///   MINT_CAP      optional supply cap in nUSD, whole units (default 0 = none)
///
/// forge script script/Deploy.s.sol --rpc-url elysium --broadcast --account <keystore>
contract Deploy is Script {
    address constant ELYSIUM_USDC = 0xb47c4C8F73F009CC0C0d3f92B388d13E293F0B65;

    function run() external {
        address usdc = vm.envOr("USDC", ELYSIUM_USDC);
        vm.startBroadcast();
        address deployer = msg.sender;
        address owner = vm.envOr("OWNER", deployer);
        address feeTo = vm.envOr("FEE_RECIPIENT", owner);
        uint256 cap = vm.envOr("MINT_CAP", uint256(0)) * 1e18;

        // Deployer owns both while wiring, then hands over.
        NUSD nusd = new NUSD(deployer);
        NUSDMinter minter = new NUSDMinter(IERC20(usdc), nusd, deployer, feeTo);
        nusd.setMinter(address(minter));
        if (cap != 0) minter.setMintCap(cap);

        if (owner != deployer) {
            // Ownable2Step: the new owner must call acceptOwnership() on both contracts.
            nusd.transferOwnership(owner);
            minter.transferOwnership(owner);
        }
        vm.stopBroadcast();

        console2.log("nUSD       ", address(nusd));
        console2.log("NUSDMinter ", address(minter));
        console2.log("USDC       ", usdc);
        console2.log("owner (pending if != deployer)", owner);
    }
}
