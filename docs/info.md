## How it works

This build is a test article, not the final design. It holds one small programmable engine, two 256x32 memories and a host link. The engine runs one instruction per clock, and takes its clock either from the chip or from a pin.

## How to test

Load a program, a data image and the settings over the host link (SPI mode 0, 48-bit frames, described in `src/spike_host.v`), then start the engine. The cocotb tests in `test/` do this for an SPI flash target, a JTAG target and an RMII receiver.

## External hardware

A host microcontroller, such as the demo board's own, and whatever drives the target bus.
