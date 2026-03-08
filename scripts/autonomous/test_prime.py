def is_prime(n):
    if n < 2:
        return False
    for i in range(2, int(n**0.5) + 1):
        if n % i == 0:
            return False
    return True


if __name__ == "__main__":
    tests = [
        (is_prime(2), True, "is_prime(2) == True"),
        (is_prime(7), True, "is_prime(7) == True"),
        (is_prime(1), False, "is_prime(1) == False"),
        (is_prime(9), False, "is_prime(9) == False"),
        (is_prime(97), True, "is_prime(97) == True"),
    ]
    for result, expected, label in tests:
        status = "PASS" if result == expected else "FAIL"
        print(f"{status}: {label}")
