/* C of the module's own, in a file of its own; its thread variable is too large for the room that initial-exec has */
static __thread char room[1 << 20];
int extra_number(void) { room[sizeof room - 1] = EXTRA; return room[sizeof room - 1]; }
