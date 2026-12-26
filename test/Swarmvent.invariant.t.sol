// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {Swarmvent} from "../src/Swarmvent.sol";
import {Test} from "./utils/MiniTest.sol";

/// @dev Drives the token as five accounts in random order and keeps its own books of what each call
///      should have done. It never reverts: forge drops a reverting handler call without failing the
///      run, so a wrong outcome is written to `violation`, which an invariant reads.
contract SwarmventHandler is Test {
    uint256 private constant SUPPLY = 1e27;
    uint256 private constant ACTORS = 5;

    Swarmvent private immutable token;

    /// @dev The first five act. The last is the token itself, which can only receive.
    address[] public accounts;

    mapping(address => uint256) public expectedBalance;
    mapping(address => mapping(address => uint256)) public expectedAllowance;

    string public violation;
    uint256 public moved;
    uint256 public spent;
    uint256 public approved;
    uint256 public refused;

    constructor(Swarmvent token_, address deployer) {
        token = token_;
        accounts.push(deployer);
        accounts.push(address(0xD157)); // distributor
        accounts.push(address(0xB001)); // pool manager
        accounts.push(address(0xA11CE));
        accounts.push(address(0xB0B));
        accounts.push(address(token_));
        expectedBalance[deployer] = SUPPLY;
    }

    /// @dev Compared here, not in the invariant, so that reading these books costs no external calls.
    function checkBooks() external view {
        uint256 sum;
        for (uint256 i; i < accounts.length; ++i) {
            address owner = accounts[i];
            uint256 held = token.balanceOf(owner);
            sum += held;
            if (held != expectedBalance[owner]) revert("a balance is not what the calls made it");
            for (uint256 j; j < accounts.length; ++j) {
                if (token.allowance(owner, accounts[j]) != expectedAllowance[owner][accounts[j]]) {
                    revert("an allowance is not what the calls made it");
                }
            }
        }
        // Tokens only ever go to these accounts, so they hold all of them.
        if (sum != SUPPLY) revert("the balances do not sum to the supply");
    }

    function transfer(uint256 fromSeed, uint256 toSeed, uint256 amount) external {
        address from = _funded(fromSeed);
        address to = _recipient(toSeed);
        amount = bound(amount, 0, expectedBalance[from]);
        _accepted(from, abi.encodeCall(IERC20.transfer, (to, amount)), "a covered transfer was refused");
        expectedBalance[from] -= amount;
        expectedBalance[to] += amount;
        if (amount != 0) ++moved;
    }

    function approve(uint256 ownerSeed, uint256 spenderSeed, uint256 amount, uint256 kind) external {
        address owner = _actor(ownerSeed);
        address spender = _actor(spenderSeed);
        kind %= 4;
        if (kind == 0) amount = type(uint256).max;
        else if (kind == 1) amount = 0;
        else if (kind == 2) amount = bound(amount, 0, SUPPLY);
        _accepted(owner, abi.encodeCall(IERC20.approve, (spender, amount)), "an approval was refused");
        expectedAllowance[owner][spender] = amount;
        ++approved;
    }

    function transferFrom(uint256 spenderSeed, uint256 ownerSeed, uint256 toSeed, uint256 amount) external {
        address owner = _funded(ownerSeed);
        address spender = _allowed(owner, spenderSeed);
        address to = _recipient(toSeed);
        uint256 allowed = expectedAllowance[owner][spender];
        amount = bound(amount, 0, _min(allowed, expectedBalance[owner]));
        _accepted(
            spender, abi.encodeCall(IERC20.transferFrom, (owner, to, amount)), "a covered transferFrom was refused"
        );
        expectedBalance[owner] -= amount;
        expectedBalance[to] += amount;
        if (allowed != type(uint256).max) expectedAllowance[owner][spender] = allowed - amount;
        if (amount != 0) ++spent;
    }

    function transferTooMuch(uint256 fromSeed, uint256 toSeed, uint256 amount) external {
        address from = _actor(fromSeed);
        uint256 held = expectedBalance[from];
        amount = bound(amount, held + 1, type(uint256).max);
        _refused(
            from,
            abi.encodeCall(IERC20.transfer, (_recipient(toSeed), amount)),
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, from, held, amount)
        );
    }

    /// @dev Above the allowance, or within it and above the balance.
    function transferFromTooMuch(uint256 spenderSeed, uint256 ownerSeed, uint256 toSeed, uint256 amount) external {
        address owner = _actor(ownerSeed);
        address spender = _allowed(owner, spenderSeed);
        uint256 allowed = expectedAllowance[owner][spender];
        uint256 held = expectedBalance[owner];
        amount = bound(amount, _min(allowed, held) + 1, type(uint256).max);
        bytes memory reason = allowed < amount
            ? abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, spender, allowed, amount)
            : abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, owner, held, amount);
        _refused(spender, abi.encodeCall(IERC20.transferFrom, (owner, _recipient(toSeed), amount)), reason);
    }

    function transferToZero(uint256 fromSeed, uint256 amount) external {
        _refused(
            _actor(fromSeed),
            abi.encodeCall(IERC20.transfer, (address(0), amount)),
            abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0))
        );
    }

    /// @dev What an owner of some other token could do, tried by everyone, the deployer included.
    function privilegedCall(uint256 callerSeed, uint256 targetSeed, uint256 which, uint256 amount) external {
        string[8] memory signatures = [
            "mint(address,uint256)",
            "burn(address,uint256)",
            "burnFrom(address,uint256)",
            "freeze(address,uint256)",
            "blacklist(address,uint256)",
            "transferOwnership(address,uint256)",
            "increaseAllowance(address,uint256)",
            "initialize(address,uint256)"
        ];
        bytes memory data = abi.encodeWithSignature(signatures[which % 8], _recipient(targetSeed), amount);
        _refused(_actor(callerSeed), data, "");
    }

    function _accepted(address from, bytes memory data, string memory problem) private {
        vm.prank(from);
        (bool ok, bytes memory returned) = address(token).call(data);
        if (!ok || keccak256(returned) != keccak256(abi.encode(true))) _violated(problem);
    }

    function _refused(address from, bytes memory data, bytes memory reason) private {
        vm.prank(from);
        (bool ok, bytes memory returned) = address(token).call(data);
        if (ok) _violated("a call that must be refused went through");
        else if (keccak256(returned) != keccak256(reason)) _violated("a call was refused for another reason");
        ++refused;
    }

    function _violated(string memory problem) private {
        if (bytes(violation).length == 0) violation = problem;
    }

    function _actor(uint256 seed) private view returns (address) {
        return accounts[seed % ACTORS];
    }

    function _recipient(uint256 seed) private view returns (address) {
        return accounts[seed % accounts.length];
    }

    /// @dev The first actor from `seed` on that holds something, so transfers are rarely empty.
    function _funded(uint256 seed) private view returns (address) {
        for (uint256 i; i < ACTORS; ++i) {
            address actor = accounts[(seed % ACTORS + i) % ACTORS];
            if (expectedBalance[actor] != 0) return actor;
        }
        return _actor(seed);
    }

    /// @dev The first actor from `seed` on that `owner` has approved, or the seed's own.
    function _allowed(address owner, uint256 seed) private view returns (address) {
        for (uint256 i; i < ACTORS; ++i) {
            address actor = accounts[(seed % ACTORS + i) % ACTORS];
            if (expectedAllowance[owner][actor] != 0) return actor;
        }
        return _actor(seed);
    }

    function _min(uint256 a, uint256 b) private pure returns (uint256) {
        return a < b ? a : b;
    }
}

/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 100
contract SwarmventInvariantTest is Test {
    uint256 private constant SUPPLY = 1e27;
    address private constant FACTORY = address(0xFAC7);

    Swarmvent private token;
    SwarmventHandler private handler;

    function setUp() public {
        vm.prank(FACTORY);
        token = new Swarmvent();
        handler = new SwarmventHandler(token, FACTORY);
    }

    /// @dev Read by forge: only the handler is called.
    function targetContracts() public view returns (address[] memory targets) {
        targets = new address[](1);
        targets[0] = address(handler);
    }

    function invariant_SupplyNeverChanges() public view {
        assertEq(token.totalSupply(), SUPPLY, "the supply changed");
    }

    /// @dev The balances sum to the supply, and every balance and allowance is what the calls so far
    ///      make it: no fee, no bystander touched.
    function invariant_BooksMatchTheCallsMadeAndSumToTheSupply() public view {
        handler.checkBooks();
        assertEq(token.balanceOf(address(0)), 0, "the zero address holds tokens");
    }

    function invariant_EveryCallEndedAsItShould() public view {
        assertEq(bytes(handler.violation()), "", "a call ended the wrong way");
    }

    /// @dev Every handler function does real work, so the invariants above are not checked over nothing.
    function test_TheHandlerReachesEveryPath() public {
        handler.transfer(0, 3, 100);
        handler.approve(3, 4, 60, 2);
        handler.transferFrom(4, 3, 1, 60);
        handler.approve(3, 4, 0, 0);
        handler.transferFrom(4, 3, 5, 10);
        assertEq(handler.moved(), 1, "moved");
        assertEq(handler.approved(), 2, "approved");
        assertEq(handler.spent(), 2, "spent");

        handler.transferTooMuch(3, 1, 31); // above the balance of 30
        handler.transferFromTooMuch(4, 3, 1, 31); // above the balance, allowance unlimited
        handler.approve(3, 4, 20, 2);
        handler.transferFromTooMuch(4, 3, 1, 21); // above the allowance
        handler.transferToZero(3, 1);
        for (uint256 i; i < 8; ++i) {
            handler.privilegedCall(0, 3, i, 1);
        }
        assertEq(handler.refused(), 12, "refused");

        assertEq(token.balanceOf(handler.accounts(3)), 30, "holder");
        assertEq(token.balanceOf(handler.accounts(1)), 60, "recipient");
        assertEq(token.balanceOf(address(token)), 10, "the token itself");
        invariant_SupplyNeverChanges();
        invariant_BooksMatchTheCallsMadeAndSumToTheSupply();
        invariant_EveryCallEndedAsItShould();
    }
}
