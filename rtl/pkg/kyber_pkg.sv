package kyber_pkg;

  localparam int Q           = 3329;
  localparam int N           = 256;
  localparam int COEFF_WIDTH = 12;
  localparam int BUS_WIDTH   = 96;
  localparam int COEFFS_PER_WORD = 8;

  localparam int ZETA        = 17;
  localparam int ZETA_INV    = 1175;
  localparam int INV_128     = 3303;
  localparam int NTT_STAGES  = 7;

  localparam int MONT_R      = 65536;
  localparam int MONT_QPRIME = 3327;
  localparam int MONT_R_MOD_Q = 2285;
  localparam int MONT_R2_MOD_Q = 1353;

  localparam int RES_2_12    = 767;
  localparam int RES_2_16    = 2285;
  localparam int RES_2_20    = 3270;

  localparam int K_512       = 2;
  localparam int ETA1_512    = 3;
  localparam int ETA2_512    = 2;
  localparam int DU_512      = 10;
  localparam int DV_512      = 4;

  localparam int K_768       = 3;
  localparam int ETA1_768    = 2;
  localparam int ETA2_768    = 2;
  localparam int DU_768      = 10;
  localparam int DV_768      = 4;

  localparam int K_1024      = 4;
  localparam int ETA1_1024   = 2;
  localparam int ETA2_1024   = 2;
  localparam int DU_1024     = 11;
  localparam int DV_1024     = 5;

  localparam int KECCAK_STATE_WIDTH = 1600;
  localparam int KECCAK_ROUNDS      = 24;
  localparam int SHAKE128_RATE      = 1344;
  localparam int SHAKE256_RATE      = 1088;
  localparam int SHA3_256_RATE      = 1088;
  localparam int SHA3_512_RATE      = 576;

  typedef enum logic [1:0] {
    SEC_LVL_512  = 2'b00,
    SEC_LVL_768  = 2'b01,
    SEC_LVL_1024 = 2'b10,
    SEC_LVL_RESERVED = 2'b11
  } sec_lvl_t;

  typedef enum logic [1:0] {
    MODE_KEYGEN = 2'b00,
    MODE_ENCAP  = 2'b01,
    MODE_DECAP  = 2'b10,
    MODE_RESERVED = 2'b11
  } kem_mode_t;

  typedef enum logic [2:0] {
    OP_IDLE       = 3'b000,
    OP_NTT        = 3'b001,
    OP_INTT       = 3'b010,
    OP_CWM        = 3'b011,
    OP_ADD        = 3'b100,
    OP_SUB        = 3'b101,
    OP_COMPRESS   = 3'b110,
    OP_DECOMPRESS = 3'b111
  } poly_op_t;

  typedef enum logic [1:0] {
    BU_MODE_CT  = 2'b00,
    BU_MODE_MAC = 2'b01,
    BU_MODE_CWM = 2'b10,
    BU_MODE_GS  = 2'b11
  } bu_mode_t;

  typedef enum logic [1:0] {
    HASH_SHAKE256 = 2'b00,
    HASH_SHA3_256 = 2'b01,
    HASH_SHA3_512 = 2'b10,
    HASH_SHAKE128 = 2'b11
  } hash_mode_t;

  typedef logic [COEFF_WIDTH-1:0] coeff_t;
  typedef logic [BUS_WIDTH-1:0]   bus_word_t;

  typedef coeff_t [COEFFS_PER_WORD-1:0] coeff_vector_t;

endpackage : kyber_pkg
