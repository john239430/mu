/** @file
  Differentiated System Description Table for a machine whose board has not
  been measured.

  WHAT THIS DESCRIBES, AND WHY IT IS SHORT

  A board DSDT names the devices soldered to a particular logic board and the
  addresses and interrupt lines they answer on. Those numbers come from reading
  a live machine's ADT and correlating it with the alias table the AIC HAL
  extension uses. For every machine that has had that done, there is a board
  package carrying the result -- T602XBoardPkg for the T602X bring-up machine,
  T8142BoardPkg for T8142's.

  This is what a machine gets when that work has not been done for its board.
  It declares only what is true without measuring anything:

    * the PCIe root bridge, entirely from PCDs the SoC family package sets from
      Asahi's device tree
    * the processor container tree, included from the SoC family package

  It deliberately does NOT declare a keyboard, a trackpad, an audio complex, a
  camera, a display, an SMC or a USB host controller. Those all need a GPIO
  number, an interrupt line or a published-GSIV alias that nobody has read off
  this machine. Copying another machine's would produce firmware that looks
  measured and is not; a device that is absent from the DSDT is merely absent,
  which is the truth.

  What still works: the machine boots, enumerates PCIe, and attaches its
  internal NVMe -- AppleNANDStorageDxe takes every address from the live ADT --
  with serial through DBG2 and a framebuffer inherited from the bootloader.

 * Copyright (c) 2026 Aurora Silicon
  SPDX-License-Identifier: BSD-2-Clause-Patent OR MIT
**/

DefinitionBlock ("DSDT.aml", "DSDT", 0x02, "Apple", "GENBOARD", 0x00000001) {
    Scope (\_SB) {
        //
        // PCIe root bridge. Every number below is a PCD that
        // <SoC>FamilyPkg.dsc.inc sets from the apcie node's `reg` and `ranges`,
        // so this is the same description the hardware gives of itself.
        //
        // Declared only when the SoC family package actually found a root
        // complex. Asahi's tree describes none for T8132 (M4) -- its /soc has
        // fifteen children, none of them a pcie node -- so the PCDs are zero
        // there, and a root bridge whose window is zero-length is both a lie
        // and an iasl error. A machine without it boots and runs from its
        // internal NVMe, because AppleNANDStorageDxe reads the live ADT; what
        // it loses is PCIe enumeration, which there is nothing to enumerate
        // without an address for the config space.
        //
        // The test cannot be on the PCD itself: the ASL toolchain substitutes
        // PCD references after the preprocessor has already run, so a #if on
        // one is evaluated against the unsubstituted text and is always true.
        // NTASI_SOC_HAS_PCIE arrives through ASLPP_FLAGS, which is how
        // NTASI_ENABLE_XHC2 already reaches ASL.
        //
#if NTASI_SOC_HAS_PCIE
        Device (PCI0) {
            Name (_HID, EISAID ("PNP0A08"))
            Name (_CID, EISAID ("PNP0A03"))
            Name (_SEG, Zero)
            Name (_BBN, Zero)
            Name (_UID, "PCI0")
            Name (_CCA, One)

            Method (_CBA, 0, NotSerialized) {
                Return (FixedPcdGet64 (PcdPciExpressBaseAddress))
            }

            Name (_CRS, ResourceTemplate () {
                WordBusNumber (ResourceProducer, MinFixed, MaxFixed, PosDecode,
                    0,
                    FixedPcdGet32 (PcdPciBusMin),
                    FixedPcdGet32 (PcdPciBusMax),
                    0,
                    FixedPcdGet32 (PcdPciBusCount))

                //
                // 32-bit window, not prefetchable. Translation is what gets
                // added to a bus address to reach the CPU-physical one, which
                // is exactly the AddressTranslation field.
                //
                QWordMemory (ResourceProducer, PosDecode, MinFixed, MaxFixed,
                    NonCacheable, ReadWrite, 0,
                    FixedPcdGet64 (PcdPciMmio32Base),
                    FixedPcdGet64 (PcdPciMmio32Limit),
                    FixedPcdGet64 (PcdPciMmio32Translation),
                    FixedPcdGet64 (PcdPciMmio32Size))

                //
                // 64-bit window, prefetchable, mapped 1:1.
                //
                QWordMemory (ResourceProducer, PosDecode, MinFixed, MaxFixed,
                    Prefetchable, ReadWrite, 0,
                    FixedPcdGet64 (PcdPciMmio64Base),
                    FixedPcdGet64 (PcdPciMmio64Limit),
                    FixedPcdGet64 (PcdPciMmio64Translation),
                    FixedPcdGet64 (PcdPciMmio64Size))
            })

            Method (_STA) {
                Return (0xF)
            }
        }
#endif

#if NTASI_ENABLE_AURA_KBD
        //
        // Emulated xHCI host controller. The aura hypervisor emulates a USB host
        // controller at this fixed MMIO window and presents the Mac's built-in
        // keyboard (read over DockChannel/MTP) as a standard USB-HID device, so
        // Windows' inbox usbxhci/hidusb/kbdhid drivers bind with nothing injected.
        // The window and the renumbered software GSIV are fixed in aura
        // (hv_xhci.c / mtp_handoff.c XHCI_BASE/XHCI_GSIV), not read from the ADT.
        //
        Device (XHC0) {
            Name (_HID, "PNP0D10")
            Name (_UID, Zero)
            Name (_CCA, Zero)
            Name (_CRS, ResourceTemplate () {
                QWordMemory (ResourceConsumer, PosDecode, MinFixed, MaxFixed,
                    NonCacheable, ReadWrite, 0,
                    0x0000000F28000000,
                    0x0000000F28001FFF,
                    0x0000000000000000,
                    0x0000000000002000)
                Interrupt (ResourceConsumer, Level, ActiveHigh, Exclusive) { 991 }
            })
            Method (_STA) {
                Return (0xF)
            }
        }
#endif

#if NTASI_ENABLE_USB_PORT2
        //
        // XHC1 -- J715's LEFT-REAR Type-C port (usb-drd1, hpm1, port-number 2) in
        // USB2 host mode, when aura hands it over (proxyclient usb policy
        // "j715-port2-host"; the proxy keeps usb-drd0, the left-front port).
        //
        //   ADT /arm-io/usb-drd1  reg[0] = 0x40a280000 size 0x11800 (DWC3: xHCI at 0)
        //                         interrupts = <1341 1342 1343 1344>
        //
        // GSIV 989 is aura's alias for AIC line 1341 (src/hv/windows/hv_aic_alias.c),
        // because Windows takes no GSIV above 1023. AcpiPlatformDxe sets AUP2 only
        // when aura's ADT marker says the port was handed over.
        //
        Name (AUP2, Zero)
        Device (XHC1) {
            Name (_HID, "PNP0D15")
            Name (_UID, 2)
            Name (_CCA, One)
            Name (_CRS, ResourceTemplate () {
                QWordMemory (ResourceConsumer, PosDecode, MinFixed, MaxFixed,
                    NonCacheable, ReadWrite, 0,
                    0x000000040A280000,
                    0x000000040A2917FF,
                    0x0000000000000000,
                    0x0000000000011800)
                Interrupt (ResourceConsumer, Level, ActiveHigh, Exclusive) { 989 }
            })
            Method (_STA) {
                If (AUP2) {
                    Return (0xF)
                }
                Return (Zero)
            }
        }
#endif

#if NTASI_ENABLE_VNVME
        //
        // PCI0 -- aura's synthetic NVMe controller in front of the internal SSD (src/aura
        // hv_vnvme.c), so Windows boots from the SSD through its inbox stornvme as an internal disk.
        // One bus, one device: 00:00.0, class 010802, no capabilities (INTx). Its BAR0 is fixed at
        // 0xF34000000 (16 KiB), which is this bridge's only window; INTA# is GSIV 988, which no
        // device of this SoC uses (990 is the GPU's). The ECAM (0xF30000000, bus 0) is in MCFG. aura traps both.
        // The name is free: T8132 has no real root complex (NTASI_SOC_HAS_PCIE = 0).
        //
        Device (PCI0) {
            Name (_HID, EISAID ("PNP0A08"))
            Name (_CID, EISAID ("PNP0A03"))
            Name (_SEG, Zero)
            Name (_BBN, Zero)
            Name (_UID, Zero)
            //
            // Not DMA-coherent, like XHC0: Windows then keeps the NVMe queues and buffers uncached and
            // does its own cache maintenance around transfers, which is what aura's EL2 copies need.
            // With _CCA One (session 95) the first admin completion never became visible to the polling
            // driver: the controller initialization timed out and Windows went down.
            //
            Name (_CCA, Zero)

            Method (_CBA, 0, NotSerialized) {
                Return (0x0000000F30000000)
            }

            Name (_CRS, ResourceTemplate () {
                WordBusNumber (ResourceProducer, MinFixed, MaxFixed, PosDecode,
                    0x0000, 0x0000, 0x0000, 0x0000, 0x0001)
                QWordMemory (ResourceProducer, PosDecode, MinFixed, MaxFixed,
                    NonCacheable, ReadWrite, 0x0,
                    0x0000000F34000000,
                    0x0000000F34003FFF,
                    0x0000000000000000,
                    0x0000000000004000)
            })

            //
            // INTA# of device 0 through a link device whose only interrupt is GSIV 988, level-triggered and
            // ACTIVE-HIGH, as QEMU's ARM virt machine does it: a GSIV given straight in _PRT means level,
            // active-low, which a GIC cannot take, and Windows never enabled the line that way (session 96).
            //
            Name (_PRT, Package () {
                Package () { 0x0000FFFF, 0, LNKA, 0 },
            })

            Device (LNKA) {
                Name (_HID, EISAID ("PNP0C0F"))
                Name (_UID, Zero)
                Name (_PRS, ResourceTemplate () {
                    Interrupt (ResourceConsumer, Level, ActiveHigh, Exclusive) { 988 }
                })
                Name (_CRS, ResourceTemplate () {
                    Interrupt (ResourceConsumer, Level, ActiveHigh, Exclusive) { 988 }
                })
                Method (_SRS, 1, NotSerialized) {
                }
            }

            Method (_STA) {
                Return (0xF)
            }
        }
#endif

#if NTASI_ENABLE_AURA_BATTERY
        //
        // BAT0 / ADP1 -- the battery and the power adapter, from the SMC through aura (src/aura
        // hv_battery.c): aura reads the SMC's battery keys and serves them on a trapped page at
        // 0xF38000000; these methods read it and Windows' inbox control-method battery driver does the
        // rest. Units mA / mAh / mV (power unit 1). GED0 turns aura's GSIV 987 into Notify()s when the
        // charge state, the adapter or the charge level changes.
        //
        OperationRegion (BATR, SystemMemory, 0x0000000F38000000, 0x3C)
        Field (BATR, DWordAcc, NoLock, Preserve) {
            BPRS, 32,
            BSTT, 32,
            BRAT, 32,
            BREM, 32,
            BVOL, 32,
            BDES, 32,
            BFCC, 32,
            BDVO, 32,
            BCYC, 32,
            BACO, 32,
            BSEQ, 32,
            BPCT, 32,
            BLID, 32,       // lid open (1) / closed (0), from the SMC (MSLD, then its lid events)
            BLSQ, 32,       // lid change count
            BBSQ, 32,       // power (Touch ID) button press count
        }
        Name (LLSQ, 0)      // the counts GED0 last notified
        Name (LBSQ, 0)

        Device (BAT0) {
            Name (_HID, EISAID ("PNP0C0A"))
            Name (_UID, Zero)
            Name (_PCL, Package () { \_SB })
            Method (_STA) {
                If (BPRS) {
                    Return (0x1F)
                }
                Return (0x0F)
            }
            Method (_BIX) {
                Name (PBIX, Package (20) {
                    0,              // revision
                    1,              // power unit: mA / mAh
                    0,              // design capacity
                    0,              // last full charge capacity
                    1,              // rechargeable
                    0,              // design voltage
                    0,              // design capacity of warning
                    0,              // design capacity of low
                    0,              // cycle count
                    95000,          // measurement accuracy (95.000 %)
                    0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF,
                    1, 1,           // granularity
                    "Internal",     // model number
                    "",             // serial number
                    "LION",         // battery type
                    "Apple"         // OEM information
                })
                Store (BDES, Index (PBIX, 2))
                Store (BFCC, Index (PBIX, 3))
                Store (BDVO, Index (PBIX, 5))
                Store (Divide (BFCC, 10), Index (PBIX, 6))
                Store (Divide (BFCC, 20), Index (PBIX, 7))
                Store (BCYC, Index (PBIX, 8))
                Return (PBIX)
            }
            Method (_BIF) {
                Name (PBIF, Package (13) {
                    1, 0, 0, 1, 0, 0, 0, 1, 1, "Internal", "", "LION", "Apple"
                })
                Store (BDES, Index (PBIF, 1))
                Store (BFCC, Index (PBIF, 2))
                Store (BDVO, Index (PBIF, 4))
                Store (Divide (BFCC, 10), Index (PBIF, 5))
                Store (Divide (BFCC, 20), Index (PBIF, 6))
                Return (PBIF)
            }
            Method (_BST) {
                Name (PBST, Package (4) { 0, 0, 0, 0 })
                Store (BSTT, Index (PBST, 0))
                Store (BRAT, Index (PBST, 1))
                Store (BREM, Index (PBST, 2))
                Store (BVOL, Index (PBST, 3))
                Return (PBST)
            }
        }

        Device (ADP1) {
            Name (_HID, "ACPI0003")
            Name (_UID, Zero)
            Name (_PCL, Package () { \_SB })
            Method (_PSR) {
                Return (BACO)
            }
            Method (_STA) {
                Return (0x0F)
            }
        }

        //
        // The lid switch and the power (Touch ID) button, from the SMC's notifications through aura.
        //
        Device (LID0) {
            Name (_HID, EISAID ("PNP0C0D"))
            Name (_UID, Zero)
            Method (_LID) {
                If (BPRS) {
                    Return (BLID)
                }
                Return (One)
            }
            Method (_STA) {
                Return (0x0F)
            }
        }

        Device (PWRB) {
            Name (_HID, EISAID ("PNP0C0C"))
            Name (_UID, Zero)
            Method (_STA) {
                Return (0x0F)
            }
        }

        Device (GED0) {
            Name (_HID, "ACPI0013")
            Name (_UID, Zero)
            Name (_CRS, ResourceTemplate () {
                Interrupt (ResourceConsumer, Edge, ActiveHigh, Exclusive) { 987 }
            })
            Method (_EVT, 1, Serialized) {
                If (LEqual (Arg0, 987)) {
                    Notify (\_SB.BAT0, 0x80)
                    Notify (\_SB.ADP1, 0x80)
                    If (LNotEqual (BLSQ, LLSQ)) {
                        Store (BLSQ, LLSQ)
                        Notify (\_SB.LID0, 0x80)
                    }
                    If (LNotEqual (BBSQ, LBSQ)) {
                        Store (BBSQ, LBSQ)
                        Notify (\_SB.PWRB, 0x80)
                    }
                }
            }
        }
#endif

#if NTASI_ENABLE_AURA_WLAN
        //
        // The Wi-Fi/Bluetooth module (Broadcom BCM4388 C2 on the internal PCIe port), driven by
        // Windows' own drivers (windows-driver bcm4388wl / bcm4388bt). aura plays the platform
        // firmware (src/aura hv_wlan.c): it powers the module, brings the PCIe link up, places
        // both functions' BARs, routes their MSIs (edge, GSIV 986 Wi-Fi / 985 Bluetooth) and
        // gives each a DMA window through the IOMMU. Its read-only info page at 0xF3C000000
        // says where everything is (BARs, config space, the window's device address) and
        // carries the module's calibration blobs; the flags word tells _STA what came up.
        //
        OperationRegion (WLIR, SystemMemory, 0x0000000F3C000000, 0x10)
        Field (WLIR, DWordAcc, NoLock, Preserve) {
            WMAG, 32,
            WVER, 32,
            WFLG, 32,
            WLNK, 32,
        }

        Device (WLAN) {
            Name (_HID, "NTAS4388")
            Name (_UID, Zero)
            Name (_CCA, One)
            Method (_STA) {
                If (LAnd (LEqual (WMAG, 0x4E494C57), And (WFLG, 0x4))) {
                    Return (0x0F)
                }
                Return (Zero)
            }
            Name (_CRS, ResourceTemplate () {
                QWordMemory (ResourceConsumer, PosDecode, MinFixed, MaxFixed, NonCacheable, ReadOnly,
                    0, 0x0000000F3C000000, 0x0000000F3C00FFFF, 0, 0x10000)
                QWordMemory (ResourceConsumer, PosDecode, MinFixed, MaxFixed, Cacheable, ReadWrite,
                    0, 0x0000000F40000000, 0x0000000F407FFFFF, 0, 0x800000)
                Interrupt (ResourceConsumer, Edge, ActiveHigh, Exclusive) { 986 }
            })
        }

        Device (BTH0) {
            Name (_HID, "NTAS438B")
            Name (_UID, Zero)
            Name (_CCA, One)
            Method (_STA) {
                If (LAnd (LEqual (WMAG, 0x4E494C57), And (WFLG, 0x8))) {
                    Return (0x0F)
                }
                Return (Zero)
            }
            // the same info page, aliased by aura at 0xF3C010000 so the two devices' ranges are disjoint
            Name (_CRS, ResourceTemplate () {
                QWordMemory (ResourceConsumer, PosDecode, MinFixed, MaxFixed, NonCacheable, ReadOnly,
                    0, 0x0000000F3C010000, 0x0000000F3C01FFFF, 0, 0x10000)
                QWordMemory (ResourceConsumer, PosDecode, MinFixed, MaxFixed, Cacheable, ReadWrite,
                    0, 0x0000000F42000000, 0x0000000F423FFFFF, 0, 0x400000)
                Interrupt (ResourceConsumer, Edge, ActiveHigh, Exclusive) { 985 }
            })
        }
#endif

        //
        // The processor containers are not here. They are the die's topology,
        // not the board's, so the SoC family package emits them as its own SSDT
        // (Cpus.asl, generated by Tools/add-soc.py). That is what lets this one
        // DSDT serve machines built on different silicon.
        //
    }
}
