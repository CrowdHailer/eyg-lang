Each line of `hands.txt` has two poker hands of five cards separated by ` | `. A card is a rank from `23456789TJQKA` followed by a suit from `CDHS`.
From low to high hands are: high card, pair, two pairs, three of a kind, straight, flush, full house, four of a kind, straight flush.
Between hands of the same kind compare the ranks, those that appear most often first and then from high to low. Aces are always high. Suits never matter. There are no ties.
Return the list of winners as the integer 1 or 2, one for each line.
