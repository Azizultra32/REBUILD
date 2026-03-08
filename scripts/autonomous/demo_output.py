def reverse_words(s):
    return ' '.join(s.split()[::-1])


def count_vowels(s):
    return sum(1 for c in s.lower() if c in 'aeiou')


if __name__ == '__main__':
    # Test reverse_words
    tests_rw = [
        (reverse_words("hello world"), "world hello"),
        (reverse_words("one two three"), "three two one"),
        (reverse_words("python"), "python"),
    ]
    for result, expected in tests_rw:
        status = "PASS" if result == expected else "FAIL"
        print(f"{status}: reverse_words -> got {result!r}, expected {expected!r}")

    # Test count_vowels
    tests_cv = [
        (count_vowels("hello"), 2),
        (count_vowels("AEIOU"), 5),
        (count_vowels("rhythm"), 0),
    ]
    for result, expected in tests_cv:
        status = "PASS" if result == expected else "FAIL"
        print(f"{status}: count_vowels -> got {result!r}, expected {expected!r}")
