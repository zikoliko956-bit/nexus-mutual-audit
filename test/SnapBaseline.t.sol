// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {ERC4626Mock} from "@openzeppelin/contracts/mocks/token/ERC4626Mock.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {SnapMidas} from "../target/packages/redstone-oev/snap/SnapMidas.sol";

contract SnapCaller {
    function pause(SnapMidas snap) external { snap.pause(); }
    function unpause(SnapMidas snap) external { snap.unpause(); }
}

contract SnapBaselineTest {
    function _deploy() internal returns (SnapMidas snap, SnapMidas implementation) {
        ERC20Mock stable = new ERC20Mock();
        ERC4626Mock vault = new ERC4626Mock(address(stable));
        implementation = new SnapMidas(vault, address(this), address(0));
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(implementation), abi.encodeWithSignature("initialize(address)", address(this))
        );
        snap = SnapMidas(address(proxy));
    }

    function testImplementationInitializerIsLocked() external {
        (SnapMidas snap, SnapMidas implementation) = _deploy();
        snap;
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

        SnapCaller caller = new SnapCaller();
        (bool unauthorized,) = address(caller).call(
            abi.encodeWithSignature("pause(address)", address(snap))
        );
        require(!unauthorized, "non-owner paused contract");

        snap.pause();
        require(snap.paused(), "pause did not persist");
        (bool unauthorizedUnpause,) = address(caller).call(
            abi.encodeWithSignature("unpause(address)", address(snap))
        );
        require(!unauthorizedUnpause, "non-owner unpaused contract");
        snap.unpause();
        require(!snap.paused(), "owner could not unpause");
    }
}
