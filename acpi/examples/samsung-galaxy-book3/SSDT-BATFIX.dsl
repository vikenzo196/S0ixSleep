/*
 * SSDT-BATFIX: filter for the wrong remaining capacity the Galaxy Book3 Ultra's EC sometimes reports (macOS only).
 *
 * After a wake (and sometimes at boot) the EC can report a remaining capacity far too low: 62 % -> 39 % in an hour of
 * sleep at 0.85 W, 0 mAh with the voltage of a full battery. The value can stay frozen for more than 10 minutes, so
 * macOS shows it, and the battery guard of S0ixSleep could shut the laptop down for nothing. The voltage and the real
 * charge are fine: the value comes back on its own later.
 *
 * _BST is wrapped. It needs the firmware's BAT1._BST renamed to XBST; on this DSDT that is the method definition
 * 14 48 14 5F 42 53 54 08 -> 14 48 14 58 42 53 54 08 (check that the pattern appears once in yours). A reading
 * more than 500 mAh below the last accepted one is replaced by the last accepted value, until it is believable:
 *   - it comes back within 500 mAh of the last accepted value (the usual case: the EC corrects itself);
 *   - or it has changed at least twice (a live value that follows the current: the charge really is lower);
 *   - or the voltage is below 14.4 V (never mask a battery that is really low);
 *   - or 60 readings in a row were held (about an hour at macOS's one reading a minute).
 * Real changes between two readings are much smaller: awake macOS reads the battery every minute (a few tens of mAh at
 * most), asleep S0ixSleep's dark wakes read it every 1-3 h (~60-200 mAh at 0.85 W).
 * BFHT counts the held readings (diagnostics).
 */
DefinitionBlock ("", "SSDT", 2, "VIK", "BATFIX", 0x00001000)
{
    External (_SB_.PC00.LPCB.H_EC.BAT1, DeviceObj)
    External (_SB_.PC00.LPCB.H_EC.BAT1.XBST, MethodObj)

    Scope (\_SB.PC00.LPCB.H_EC.BAT1)
    {
        Name (BFGD, Ones)   // last accepted remaining capacity (mAh), Ones = none yet
        Name (BFSV, Ones)   // suspicious value seen at the last reading
        Name (BFMV, Zero)   // how many times the suspicious value changed
        Name (BFHN, Zero)   // readings held in a row
        Name (BFHT, Zero)   // readings held in total

        Method (_BST, 0, Serialized)  // _BST: Battery Status
        {
            Local0 = XBST ()
            If (!_OSI ("Darwin"))
            {
                Return (Local0)
            }

            Local1 = DerefOf (Local0 [0x02])
            Local2 = DerefOf (Local0 [0x03])
            If ((Local1 != 0xFFFFFFFF))
            {
                If ((BFGD != Ones))
                {
                    If ((((Local1 + 0x01F4) < BFGD) && (Local2 >= 0x3840)) && (BFHN < 0x3C))
                    {
                        If ((Local1 != BFSV))
                        {
                            If ((BFSV != Ones))
                            {
                                BFMV++
                            }

                            BFSV = Local1
                        }

                        If ((BFMV < 0x02))
                        {
                            BFHN++
                            BFHT++
                            Local0 [0x02] = BFGD /* \_SB_.PC00.LPCB.H_EC.BAT1.BFGD */
                            Return (Local0)
                        }
                    }
                }

                BFGD = Local1
                BFSV = Ones
                BFMV = Zero
                BFHN = Zero
            }

            Return (Local0)
        }
    }
}
