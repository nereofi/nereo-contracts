// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";

/// @title nUSD — NEREO USD
/// @notice 18-decimal dollar stablecoin on Elysium. Only the minter (the NUSDMinter
///         peg module, which holds USDC 1:1 behind every nUSD) can mint or burn.
/// @dev The owner can point minting at a new module. Put ownership behind a
///      multisig + timelock before launch: whoever controls the minter controls supply.
contract NUSD is ERC20, ERC20Permit, Ownable2Step {
    /// @notice The only address allowed to mint and burn.
    address public minter;

    event MinterUpdated(address indexed previousMinter, address indexed newMinter);

    error NotMinter();
    error ZeroAddress();

    constructor(address initialOwner) ERC20("NEREO USD", "nUSD") ERC20Permit("NEREO USD") Ownable(initialOwner) {}

    modifier onlyMinter() {
        if (msg.sender != minter) revert NotMinter();
        _;
    }

    /// @notice Set the peg module that may mint and burn.
    function setMinter(address newMinter) external onlyOwner {
        if (newMinter == address(0)) revert ZeroAddress();
        emit MinterUpdated(minter, newMinter);
        minter = newMinter;
    }

    function mint(address to, uint256 amount) external onlyMinter {
        _mint(to, amount);
    }

    /// @notice Burn from `from`; the minter must hold an allowance unless burning its own balance.
    function burnFrom(address from, uint256 amount) external onlyMinter {
        if (from != msg.sender) _spendAllowance(from, msg.sender, amount);
        _burn(from, amount);
    }
}
