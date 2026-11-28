# Test 06: BRAM Arrays — literals, [v]*N, len, negative indexing, Sieve & Sort
arr = [10, 20, 30, 40, 50]
print("lit:", len(arr), arr[0], arr[2], arr[-1], arr[-2])
arr[-1] += 7
arr[1] = arr[1] * 3
print("mut:", arr[1], arr[4])

# Sieve of Eratosthenes up to 1000
n = 1000
is_prime = [1] * (n + 1)
is_prime[0] = 0
is_prime[1] = 0
p = 2
while p * p <= n:
    if is_prime[p] == 1:
        m = p * p
        while m <= n:
            is_prime[m] = 0
            m += p
    p += 1

count = 0
last_p = 0
for i in range(n + 1):
    if is_prime[i] == 1:
        count += 1
        last_p = i
print("sieve 1000:", count, last_p)

# Insertion sort on BRAM bank
data = [64, 34, 25, 12, 22, 11, 90, -5, 0, 42]
k = len(data)
for i in range(1, k):
    key = data[i]
    j = i - 1
    while j >= 0 and data[j] > key:
        data[j + 1] = data[j]
        j -= 1
    data[j + 1] = key

for i in range(k):
    print(data[i])
