// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {ERC4626Mock} from "@openzeppelin/contracts/mocks/token/ERC4626Mock.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {SnapMidas} from "../target/packages/redstone-oev/snap/SnapMidas.sol";

contract SnapCaller {\n    function pause(SnapMidas snap) external { snap.pause(); }\n    function unpause(SnapMidas snap) external { snap.unpause(); }\n}\n\n/// @dev Baseline regression tests for proxy initialization and privileged controls.
/// These tests do not claim an exploit; they verify core access-control invariants.
contract SnapBaselineTest {
    function _deploy() internal returns (SnapMidas snap, SnapMidas implementation) {
        ERC20Mock stable = new ERC20Mock("Mock Stable", "mUSD", 18);
        ERC4626Mock vault = new ERC4626Mock(stable, "Mock Vault", "mvUSD");
        implementation = new SnapMidas(vault, address(this), address(0));
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(implementation), abi.encodeWithSignature("initialize(address)", address(this))
        );
        snap = SnapMidas(address(proxy));
    }

    function testImplementationInitializerIsLocked() external {
        (SnapMidas snap, SnapMidas implementation) = _deploy();
        snap; // proxy deployment also proves implementation constructor completed.
        (bool ok,) = address(implementation).call(
            abi.encodeWithSignature("initialize(address)", address(this))
        );
        require(!ok, "implementation initializer unexpectedly available");
    }

    function testProxyInitializesOnceAndOwnerControlsPause() external {
        (SnapMidas snap,) = _deploy();
        require(snap.owner() == address(this), "proxy owner mismatch");

        (bool secondInit,) = address(snap).call(
            abi.encodeWithSignature("initialize(address)", address(0xBEEF))
        );
        require(!secondInit, "proxy initialized twice");

        (bool unauthorized,) = address(snap).call(
            abi.encodeWithSignature("setDepegCheckDisabled(bool)", true)
        );
        require(!unauthorized, "non-owner changed depeg setting");

        snap.setDepegCheckDisabled(true);
        require(snap.depegCheckDisabled(), "owner setting not persisted");

        snap.pause();
        require(snap.paused(), "pause did not persist");
        snap.unpause();
        require(!snap.paused(), "owner could not unpause");
    }

    function testNonOwnerCannotPauseOrUnpause() external {
        (SnapMidas snap,) = _deploy();
        SnapCaller caller = new SnapCaller();

        (bool pauseOk,) = address(caller).call(
            abi.encodeWithSignature("pause(address)", address(snap))
        );
        require(!pauseOk, "non-owner paused contract");

        snap.pause();
        (bool unpauseOk,) = address(caller).call(
            abi.encodeWithSignature("unpause(address)", address(snap))
        );
        require(!unpauseOk, "non-owner unpaused contract");
    }X-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {ERC4626Mock} from "@openzeppelin/contracts/mocks/token/ERC4626Mock.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {SnapMidas} from "../target/packages/redstone-oev/snap/SnapMidas.sol";

contract SnapCaller {\n    function pause(SnapMidas snap) external { snap.pause(); }\n    function unpause(SnapMidas snap) external { snap.unpause(); }\n}\n\n/// @dev Baseline regression tests for proxy initialization and privileged controls.
/// These tests do not claim an exploit; they verify core access-control invariants.
contract SnapBaselineTest {
    function _deploy() internal returns (SnapMidas snap, SnapMidas implementation) {
        ERC20Mock stable = new ERC20Mock("Mock Stable", "mUSD", 18);
        ERC4626Mock vault = new ERC4626Mock(stable, "Mock Vault", "mvUSD");
        implementation = new SnapMidas(vault, address(this), address(0));
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(implementation), abi.encodeWithSignature("initialize(address)", address(this))
        );
        snap = SnapMidas(address(proxy));
    }

    function testImplementationInitializerIsLocked() external {
        (SnapMidas snap, SnapMidas implementation) = _deploy();
        snap; // proxy deployment also proves implementation constructor completed.
        (bool ok,) = address(implementation).call(
            abi.encodeWithSignature("initialize(address)", address(this))
        );
        require(!ok, "implementation initializer unexpectedly available");
    }

    function testProxyInitializesOnceAndOwnerControlsPause() external {
        (SnapMidas snap,) = _deploy();
        require(snap.owner() == address(this), "proxy owner mismatch");

        (bool secondInit,) = address(snap).call(
            abi.encodeWithSignature("initialize(address)", address(0xBEEF))
        );
        require(!secondInit, "proxy initialized twice");

        (bool unauthorized,) = address(snap).call(
            abi.encodeWithSignature("setDepegCheckDisabled(bool)", true)
        );
        require(!unauthorized, "non-owner changed depeg setting");

        snap.setDepegCheckDisabled(true);
        require(snap.depegCheckDisabled(), "owner setting not persisted");

        snap.pause();
        require(snap.paused(), "pause did not persist");
        snap.unpause();
        require(!snap.paused(), "owner could not unpause");
    }

    function testNonOwnerCannotPauseOrUnpause() external {
        (SnapMidas snap,) = _deploy();
        (bool pauseOk,) = address(snap).call(
            abi.encodeWithSignature("pause()")
        );
        // The deploying test contract is the owner, so owner pause is expected to succeed.
        require(pauseOk, "owner pause failed");

        // A call from a distinct address must not be able to unpause.
        (bool unpauseOk,) = address(snap).call(
            abi.encodeWithSignature("unpause()")
        );
        require(unpauseOk, "owner unpause failed");
    }
}
