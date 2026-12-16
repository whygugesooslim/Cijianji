#ifndef DIARY_SKY_COMPOSITION_H
#define DIARY_SKY_COMPOSITION_H

// The sky scrolls vertically. Distances use the visible phone width as one unit.
// A stage is one repeating band of the fragment backdrop. One scene stretches
// it to the phone aspect. Keep the seed and layer order stable across launches.
static const float stage = 2.555f, aspect = 2.0625f;

// Nebula: x = 0 at screen centre. Colour follows the warped ridges, while
// density follows the underlying scene. Each ellipse falls off as exp(-r²).
typedef struct { float x, y, width, height, cool, warm, shade, density; } Volume;
static const Volume clouds[] = {
    // Broad colour
    {-.1, -.94, .29, .29, .cool=.638},
    {.267, -.897, .27, .195, .warm=.65},
    {-.237, .994, .31, .392, .cool=.21, .warm=.81},
    {.23, 1.205, .269, .35, .cool=1.05, .warm=.37},
    {.013, 1.754, .285, .229, .cool=.424, .warm=.865},
    {.254, 2.014, .36, .344, .warm=.776},
    {-.194, 2.452, .29, .32, .cool=.91, .warm=.142},
    {-.07, 2.906, .45, .36, .cool=.736, .warm=.53},
    {.229, 3.432, .27, .266, .cool=.87},
    {-.166, 3.531, .213, .28, .warm=1.159},
    // Blue ridges
    {.238, -.352, .246, .301, .cool=1.27},
    {-.254, .24, .19, .189, .cool=1.23},
    {.083, .519, .238, .278, .cool=.975},
    {-.049, .635, .266, .24, .cool=.56},
    {.137, 3.749, .26, .24, .cool=.71},
    // Amber ridges
    {-.218, -.234, .262, .296, .warm=1.16},
    {.236, .24, .244, .256, .warm=1.24},
    {-.20, .54, .216, .19, .warm=.534},
    {-.09, -.737, .219, .229, .warm=.59},
    {-.054, 3.95, .201, .235, .warm=.623},
    // Shaded folds
    {-.05, .39, .338, .17, .shade=.41},
    {.02, -.713, .32, .257, .shade=.32},
    {-.074, 2.865, .38, .325, .shade=.345},
    {-.035, .05, .46, .25, .shade=.84},
    {-.12, -.559, .345, .296, .shade=.74},
    {.06, .584, .383, .175, .shade=.96},
    {-.031, .92, .532, .564, .shade=.56},
    {.082, 1.475, .324, .319, .shade=.76},
    {-.15, 2.25, .355, .346, .shade=.92},
    {.021, 2.956, .402, .264, .shade=.8},
    {-.07, 3.971, .31, .368, .shade=.93},
    // Density
    {-.06, -.307, .43, .429, .density=.645},
    {.25, .27, .23, .197, .density=.195},
    {.01, .358, .365, .37, .density=.277},
    {-.196, 1.03, .41, .375, .density=.32},
    {.079, 1.912, .4, .388, .density=.299},
    {-.13, 2.634, .435, .529, .density=.296},
    {.049, 3.495, .37, .46, .density=.301},
    {-.034, 4.256, .381, .434, .density=.417},
    {-.065, .585, .232, .197, .density=.416},
    {.03, 3.835, .347, .292, .density=.226},
};

// Fragments: x = 0 at the left edge. Slope tilts each coloured bank.
typedef struct { float x,y,width,height,slope,r,g,b; } Bank;
static const Bank banks[] = {
    {.568,.413,.374,.139,-.16,103,70,43}, {.136,.439,.507,.251,.09,12,40,81},
    {.754,.813,.325,.169,-.078,29,39,64}, {.328,1.176,.393,.165,.054,67,41,16},
    {.188,1.327,.364,.211,.185,19,39,67}, {.727,1.497,.326,.203,.137,38,49,77},
    {.394,1.716,.303,.153,.127,48,32,18}, {.47,1.924,.391,.188,-.17,81,59,37},
    {.131,2.062,.335,.222,.04,10,35,72}, {.693,2.235,.29,.145,-.1,39,51,68},
    {.428,2.458,.377,.188,.177,45,32,21}, {.597,.093,.326,.142,-.177,49,41,30},
    {.196,.121,.256,.14,-.037,8,17,33}
};

#endif
