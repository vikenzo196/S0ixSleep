/*
 * SSDT-S0IXIDLE: macOS Deep Idle (IOPMSystemSleepType 7) instead of S3.
 *
 * Real Macs with an S0 sleep define \_SB.LPS0 and \_GPE.LXEN; when both return One, AppleACPIPlatform publishes
 * IOPMDeepIdleSupported and macOS ends each sleep with XNU's acpi_idle_kernel (the boot CPU halted in its deepest
 * C-state, local APIC on, woken by an interrupt) instead of writing SLP_TYP. S0ixSleep then works through its platform
 * actions (S0ixSleepIdle) instead of its acpi_sleep_kernel route. Darwin only: other systems see Zero.
 *
 * Based on SSDT-DEEPIDLE from S0ixStandby (https://github.com/labrouss/S0ixStandby),
 * Copyright (c) 2026, The S0ixStandby Authors, BSD 3-Clause License.
 */
DefinitionBlock ("", "SSDT", 2, "S0IX", "S0IDLE", 0x00001000)
{
    Scope (\_SB)
    {
        Method (LPS0, 0, NotSerialized)
        {
            If (_OSI ("Darwin"))
            {
                Return (One)
            }
            Return (Zero)
        }
    }
    Scope (\_GPE)
    {
        Method (LXEN, 0, NotSerialized)
        {
            If (_OSI ("Darwin"))
            {
                Return (One)
            }
            Return (Zero)
        }
    }
}
