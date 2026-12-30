//
//  isunsupported.swift
//  lara
//
//  Created by ruter on 30.03.26.
//

import UIKit
import Darwin

func devicemachine() -> String {
    var sysinfo = utsname()
    uname(&sysinfo)

    let mirror = Mirror(reflecting: sysinfo.machine)
    return mirror.children.reduce("") { identifier, element in
        guard let value = element.value as? Int8, value != 0 else { return identifier }
        return identifier + String(UnicodeScalar(UInt8(value)))
    }
}

func hasmie() -> Bool {
    let machine = devicemachine()
    
    if machine.contains("iPhone18,") {
        return true
    }
    
    return false
}

// 是否走旧链（上游 lara DarkSword，iOS 27 以下）
func useOldChain() -> Bool {
    return ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27
}

// 双链合并后的支持范围：
// 旧链 17.0–18.7.1 / 26.0–26.0.1（MIE 机型 iPhone18 系列除外）
// 新链 27.0–27.2.1
func isSupportedSystem() -> Bool {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    switch v.majorVersion {
    case 17:
        return !hasmie()
    case 18:
        if v.minorVersion > 7 { return false }
        if v.minorVersion == 7 && v.patchVersion > 1 { return false }
        return !hasmie()
    case 26:
        if v.minorVersion > 0 { return false }
        if v.patchVersion > 1 { return false }
        return !hasmie()
    case 27:
        if v.minorVersion > 2 { return false }
        if v.minorVersion == 2 && v.patchVersion > 1 { return false }
        return true
    default:
        return false
    }
}

func isunsupported() -> Bool {
    if isdebugged() { return true }
    return !isSupportedSystem()
}
