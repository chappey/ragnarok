#+vet !unused-procedures
/*
Instruments: from notes to samples, for programs that make their own music. The caller owns all memory and says when; nothing
here takes more time than the frames it is asked for. Services 82

  fm.odin  the chip of the AdLib card
*/
package synth

RATE :: 48_000 // samples in a second, as they are played

Frame :: [2]i16 // the same as in lib:ipc, which only runs on Ragnarök
